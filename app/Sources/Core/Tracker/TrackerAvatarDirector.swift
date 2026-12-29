import Foundation

/// The class avatar's timings, in seconds. A view never states a duration (.agents/skills/app-ui/references/motion.md). The art's own lengths (a one-shot's,
/// a finish's) come from the class's `animation.json`.
public enum TrackerAvatarTiming {
    /// A steady pose stays this long before a different one shows, so tool calls that change several times a second
    /// don't flicker. Calling out is the exception: it doesn't wait for the hold (it still waits for a block that has an end).
    public static let holdSeconds: TimeInterval = 1.0
    /// How far past a stance's cut a shortened enter is read from, so the clock's rounding can't show the step before it.
    static let cutMargin: TimeInterval = 0.000_001
}

/// What the avatar shows at one instant.
public struct TrackerAvatarFrame: Equatable {
    /// The pose on screen; nil when the attached session shows no avatar.
    public let pose: TrackerAvatarPose?
    /// When the frame changes on its own, so the view knows when to ask again; nil when it won't.
    public let nextChange: TimeInterval?
    /// How many pose beats have started so far. A beat on the same pose as the one before still starts afresh, so the view
    /// replays that pose's one-shot when this rises.
    public let beat: Int
    /// How far into a finish the avatar is, while `pose` finishes: a steady pose leaving for another pose, or a summoning cast's finish
    /// on its cue. Nil otherwise. The view reads each layer's frame at this time from the finish's tracks.
    public let finishElapsed: TimeInterval?
    /// How far into an enter the avatar is, while `pose` enters: a steady pose's enter, or a summoning cast's on its cue. Nil
    /// otherwise, so the loop plays. The view reads each layer's frame at this time from the enter's tracks.
    public let enterElapsed: TimeInterval?
}

/// Decides the class avatar's pose. It is pure: the view feeds it the attached session and the
/// events, and asks for a frame at a clock time. Times are seconds from one clock, the same one each call uses, and that
/// clock is the wall clock.
///
/// - Nothing that has an end is cut: an enter, a finish and a one-shot (a cue's beat, the bow) always play to their end. A loop has
///   no end, so it is left whenever another pose is wanted or a cue starts: its own finish plays first, if it has one. A cue, a
///   steady change and calling out each wait for the block on screen to end, never for each other beyond that.
/// - The steady pose follows the attached session (`TrackerAvatarPose.pose(for:catalog:turnUsedTool:)`), when it has art: a master's class or a
///   worker's familiar, which takes the same rules without cues. A familiar works from its turn's first tool to the turn's end, and
///   thinks before that (`noteToolUse`). A change
///   holds the pose on screen for `holdSeconds` before the next one shows (and until its enter has ended), and only the latest
///   desired pose is kept meanwhile. Calling out skips the hold, and jumps ahead of the queued cues, but follows the same rule
///   otherwise: the loop it leaves finishes first and an enter or a finish on screen ends first. A steady change also waits for
///   the cues queued or playing.
/// - Every turn the director saw working bows once when it ends, when the class has a bow. The bow waits for the
///   sub-agents of that turn to stop, then waits for the pose's hold like any other change. The pose's finish plays first,
///   and the bow plays for its one-shot's length.
///   Attaching to a done session, or switching to one, shows its steady pose with no bow.
/// - A steady pose with an `enter` plays it once when it comes on screen (on attach, a switch, a change or a calling out cut-in),
///   then its loop. The hold counts from the pose's arrival, so the enter counts toward it. A pose that continues doesn't replay
///   its enter, and Reduce Motion skips it.
/// - A steady pose with a `finish` plays it when it leaves for another pose, once the hold has run, and the new pose shows (on its
///   own enter, if it has one) when the finish ends. A pose without a finish snaps, and Reduce Motion skips it.
/// - A pose may name a stance (`TrackerAvatarStance`), which its enter takes and its finish leaves. A finish that reaches the part
///   that leaves it ends there when what follows stands in the same stance, and otherwise plays it out. An enter that comes from
///   that stance opens after the part that takes it. A one-shot has no stance.
/// - Events play as cues, one after another: a cue is one or two beats, each holding a pose. A cue waits
///   for an enter, a finish or a bow on screen to end, then leaves a loop through the loop's finish before its first beat. The loop
///   doesn't come back after the cues: the pose wanted then shows on its enter. At most `queueCapacity` cues wait behind the one playing; a
///   burst past that drops the newest.
/// - A spawn casts the summoning first: its enter, one loop cycle and its finish, on one beat, then the release. When the summoning
///   is on screen already (its command is still running), the release waits for that summoning to finish instead. A message plays
///   the release, and a worker's report plays the catch as it arrives. A class without a release or a catch plays none, so a
///   spawn there casts the summoning alone.
/// - A class with talking talks once for each new thing the master says, as a cue of one beat. At most one more talk waits
///   behind the one playing or waiting; a class without talking answers no speech. Unlike the other cues, no talk starts while
///   calling out is wanted: a waiting talk is dropped, as is new speech, since a master says something right before it asks
///   and the words are stale once answered. A talk on screen plays to its end first.
public struct TrackerAvatarDirector {
    public static let queueCapacity = 4
    /// The talks playing or waiting at once: the one on, and one more.
    public static let talkCapacity = 2

    /// One step of a cue: a pose held for `seconds`. A cast's beat plays its enter, one loop cycle and its finish, in that order.
    private struct Beat: Equatable {
        let pose: TrackerAvatarPose
        let seconds: TimeInterval
        var cast: CastCue?
    }

    /// The phases of a cast on its beat, in seconds: its enter, one loop cycle, then its finish.
    private struct CastCue: Equatable {
        let enter: TimeInterval
        let loop: TimeInterval
        let finish: TimeInterval
        let stance: TrackerAvatarStance?

        var seconds: TimeInterval {
            enter + loop + finish
        }
    }

    private let reducesMotion: Bool
    private let catalog: TrackerAvatarCatalog
    private var attachedID: String?
    /// The attached session as last observed. It shows an avatar only when its class has art (`animation`).
    private var session: TrackerSession?
    private var attachedIsWorking = false
    private var attachedIsDone = false
    /// The director saw the attached session working since its last turn ended, so the turn's end earns a bow.
    private var turnWorked = false
    /// The attached turn has used a tool (`noteToolUse`), so a familiar's pose stays working between its tools. A master's pose ignores it.
    private var turnUsedTool = false
    /// A turn that ended, waiting for its sub-agents to stop before its bow.
    private var bowPending = false
    /// The bow is wanted: from the turn's end until it has played.
    private var bowRequested = false
    /// When the bow came on screen; it plays for `bowSeconds` from here.
    private var bowShownSince: TimeInterval?
    private var steadyWanted: TrackerAvatarPose?
    private var steadyShown: TrackerAvatarPose?
    private var steadyShownSince: TimeInterval = 0
    /// When the steady pose last changed, so its enter started then. Unlike the hold's clock, a show of the same pose leaves it,
    /// so a pose that continues doesn't replay its enter.
    private var enterSince: TimeInterval = 0
    /// Cues waiting to play, in order. `playing` holds the beats left of the cue on now.
    private var queued: [[Beat]] = []
    private var playing: [Beat] = []
    /// The time from which the next beat could start, were nothing on screen: the end of the beat before, or the arrival of the
    /// cue that found the avatar idle. A block that has an end can only push the start later.
    private var slotFreeAt: TimeInterval = 0
    private var beatPose: TrackerAvatarPose?
    private var beatEnd: TimeInterval?
    private var beatCount = 0
    /// A steady pose's finish in progress: its tracks play from `startedAt`, and the pose wanted then shows when they end.
    private var finishing: Finish?
    /// The cast cue on the beat now, and when its beat began; its phases time the enter and the finish on that beat.
    private var beatCast: CastCue?
    private var beatStartedAt: TimeInterval = 0
    /// Spawns whose release waits for the summoning on screen to finish. Each entry is one cue's beats, queued when that summoning ends.
    private var waitingForSummoning: [[Beat]] = []
    /// The stance the figure stands in, as the last enter or beat left it; nil in the class's normal stance.
    private var heldStance: String?
    /// When the cast's finish on the beat now reaches the part that leaves its stance, until that is decided. `beatEnd` stands there
    /// meanwhile.
    private var beatDrawsAt: TimeInterval?

    /// The finish of the loop a cue leaves, once it has played: the figure rests on its last frame until a beat covers it, and the
    /// pose wanted when the cues run out shows on its enter, never the loop that finished. Nil when no cue has left the loop.
    private var rest: Finish?

    private struct Finish: Equatable {
        let block: TrackerAvatarBlock
        let startedAt: TimeInterval
        /// Whether it plays because a cue is leaving the loop, not because another steady pose is wanted.
        let forCue: Bool
        var end: TimeInterval
        /// When it reaches the part that leaves the pose's stance, until that is decided. `end` stands there meanwhile.
        var drawsAt: TimeInterval?
    }

    public init(reducesMotion: Bool, catalog: TrackerAvatarCatalog) {
        self.reducesMotion = reducesMotion
        self.catalog = catalog
    }

    /// The attached session's class art, when it has any. Without it the session shows no avatar.
    private var animation: TrackerAvatarAnimation? {
        catalog.animation(for: session)
    }

    /// The attached session, updated. A different session shows its steady pose at once, with no bow and no queued events.
    public mutating func observe(_ session: TrackerSession?, at now: TimeInterval) {
        guard session?.id == attachedID else {
            switchSession(to: session, at: now)
            return
        }
        // A view that asks late must not let this payload decide a stance that was already due.
        if let drawsAt = finishing?.drawsAt ?? beatDrawsAt, drawsAt < now {
            advance(to: drawsAt)
        }
        updateTurn(session)
        advance(to: now)
    }

    /// An event the avatar answers. Its cue waits behind the cues already queued, and is dropped when the queue is full. An
    /// attached session without an avatar answers nothing.
    public mutating func answer(_ event: TrackerAvatarEvent, at now: TimeInterval) {
        // Only a master's class has cues: a familiar, a worker's avatar, answers none.
        guard let animation, catalog.classID(for: session) != nil, queued.count + waitingForSummoning.count < Self.queueCapacity else {
            return
        }
        if event == .spoke {
            guard animation.animation(for: .talking) != nil else {
                return
            }
            // The clock moves first, so a talk that has ended no longer counts.
            advance(to: now)
            guard talksAhead < Self.talkCapacity else {
                return
            }
        }
        if case .spawned = event, steadyShown == .summoning {
            let release = oneShot(.release, animation)
            if !release.isEmpty {
                waitingForSummoning.append(release)
            }
            return
        }
        let cue = cue(for: event, animation: animation)
        if !cue.isEmpty {
            enqueue(cue, at: now)
        }
    }

    /// The talks on screen or waiting. A talk is a cue of one beat.
    private var talksAhead: Int {
        (beatPose == .talking ? 1 : 0) + queued.filter(Self.isTalk).count
    }

    private static func isTalk(_ cue: [Beat]) -> Bool {
        cue.first?.pose == .talking
    }

    /// The frame at `now`.
    public mutating func frame(at now: TimeInterval) -> TrackerAvatarFrame {
        advance(to: now)
        return TrackerAvatarFrame(
            pose: beatPose ?? steadyShown,
            nextChange: nextChange(after: now),
            beat: beatCount,
            finishElapsed: finishElapsed(at: now),
            enterElapsed: enterElapsed(at: now)
        )
    }

    private mutating func switchSession(to session: TrackerSession?, at now: TimeInterval) {
        attachedID = session?.id
        self.session = session
        queued = []
        waitingForSummoning = []
        playing = []
        beatPose = nil
        beatEnd = nil
        beatCast = nil
        beatDrawsAt = nil
        heldStance = nil
        finishing = nil
        rest = nil
        bowPending = false
        bowRequested = false
        bowShownSince = nil
        attachedIsWorking = isWorking(session)
        attachedIsDone = isDone(session)
        turnWorked = attachedIsWorking
        turnUsedTool = false
        noteToolUse(of: session)
        steadyWanted = wantedSteady()
        show(steadyWanted, at: now)
    }

    /// Reads the attached session's turn: whether it has worked, and whether a turn that ends now earns a bow.
    private mutating func updateTurn(_ session: TrackerSession?) {
        self.session = session
        noteToolUse(of: session)
        let working = isWorking(session)
        let done = isDone(session)
        if working {
            turnWorked = true
        }
        if done && !attachedIsDone {
            if turnWorked {
                bowPending = true
            }
            turnWorked = false
        }
        if !done {
            // Work resumed: the turn that was ending isn't over, so its bow no longer applies.
            bowPending = false
            bowRequested = false
            bowShownSince = nil
        }
        attachedIsWorking = working
        attachedIsDone = done
    }

    /// Remembers whether the attached turn has used a tool: a tool in flight (`cast`), or sub-agents, which only a tool starts. A cast
    /// or sub-agents seen while the turn is under way (working, or blocked on a question) mark it, and a turn that ends (done, stopped or
    /// error) clears it. Blocked is no end, since work resumes in the same turn, and idle is none either: a done turn goes idle later, and
    /// an unreadable state reads as idle mid-turn. A payload carries only the tool running when it was cut, so a tool that starts and ends
    /// between two payloads is never seen: the turn then thinks until a tool that is seen.
    private mutating func noteToolUse(of session: TrackerSession?) {
        guard let session else {
            turnUsedTool = false
            return
        }
        switch TrackerStatusClassifier.classify(session).kind {
        case .working, .blocked, .needsInput:
            if session.cast != nil || session.activeSubagents > 0 {
                turnUsedTool = true
            }
        case .done, .stopped, .error:
            turnUsedTool = false
        case .idle:
            break
        }
    }

    private func cue(for event: TrackerAvatarEvent, animation: TrackerAvatarAnimation) -> [Beat] {
        switch event {
        case .spoke:
            return oneShot(.talking, animation)
        case .spawned:
            return [summoningCast(animation)] + oneShot(.release, animation)
        case .messaged:
            return oneShot(.release, animation)
        case .reported:
            return oneShot(.catching, animation)
        }
    }

    /// The summoning cast's beat: its enter, one loop cycle and its finish.
    private func summoningCast(_ animation: TrackerAvatarAnimation) -> Beat {
        let summoning = animation.animation(for: .summoning)
        let cast = CastCue(
            enter: summoning?.enter?.seconds ?? 0,
            loop: summoning?.loop?.seconds ?? 0,
            finish: summoning?.finish?.seconds ?? 0,
            stance: stance(of: .summoning)
        )
        return Beat(pose: .summoning, seconds: cast.seconds, cast: cast)
    }

    /// A one-shot's beat; none for a class whose art leaves the pose out.
    private func oneShot(_ pose: TrackerAvatarPose, _ animation: TrackerAvatarAnimation) -> [Beat] {
        animation.animation(for: pose) == nil ? [] : [Beat(pose: pose, seconds: animation.onceSeconds(for: pose))]
    }

    /// Queues a cue. The clock moves to `now` first, so a cue that arrives after an idle gap starts now, not at the end of
    /// the beat before it.
    private mutating func enqueue(_ cue: [Beat], at now: TimeInterval) {
        advance(to: now)
        if beatEnd == nil, !hasBeats {
            slotFreeAt = now
        }
        queued.append(cue)
        advance(to: now)
    }

    /// Ends the beats that are over, starts the next ones, and applies the steady pose once it has held. A finish that has played ends
    /// before the next beat starts, so a beat that waited for it begins on the steady pose it led to.
    private mutating func advance(to now: TimeInterval) {
        endFinish(at: now)
        startQueuedBeat(at: now)
        decideDraw(at: now)
        while let end = beatEnd, now >= end {
            startBeat(at: end)
            decideDraw(at: now)
        }
        endFinish(at: now)
        startQueuedBeat(at: now)
        updateBow(at: now)
        applySteady(at: now)
        startQueuedBeat(at: now)
    }

    /// Whether any beat is playing or waiting to play, the one on screen included.
    private var hasBeats: Bool {
        !playing.isEmpty || !queued.isEmpty
    }

    /// When the block with an end that the steady pose is in ends, if it is in one: its finish, its enter, or its bow. A loop has no
    /// end, so nil leaves the pose free to be left or cut in on. Under Reduce Motion nothing has an end.
    private var steadyBlockEnd: TimeInterval? {
        guard !reducesMotion else {
            return nil
        }
        if let finishing {
            return finishing.end
        }
        var end = steadyEnter.map { enterSince + $0.seconds }
        if steadyShown == .bow {
            end = max(end ?? 0, steadyShownSince + bowSeconds)
        }
        return end
    }

    /// Starts the next queued beat when none is playing and nothing on screen has an end ahead of it, at the moment that was so:
    /// the beat's slot freed, or the block on screen ended, whichever came last.
    private mutating func startQueuedBeat(at now: TimeInterval) {
        guard beatEnd == nil, hasBeats else {
            return
        }
        let start = max(slotFreeAt, steadyBlockEnd ?? slotFreeAt)
        guard start <= now else {
            return
        }
        startBeat(at: start)
    }

    /// Ends the beat on screen at `start` and starts the next at once, when nothing on screen has an end ahead of `start`: otherwise
    /// the avatar goes back to the steady pose and the beat waits for that block to end. Calling out may come on screen first: it
    /// doesn't wait behind the cues. With nothing left, the avatar falls back to its steady pose, which may now change.
    private mutating func startBeat(at start: TimeInterval) {
        beatPose = nil
        beatEnd = nil
        beatCast = nil
        beatDrawsAt = nil
        slotFreeAt = start
        applySteady(at: start)
        guard hasBeats else {
            return
        }
        if let blockEnd = steadyBlockEnd, start < blockEnd {
            return
        }
        // A cue that leaves a loop leaves it through its finish, which plays before the cue's first beat. Calling out can come back
        // between a cue's beats, and a pose with a stance is left the same way there.
        if rest == nil, playing.isEmpty || stance(of: steadyShown) != nil,
           let shown = steadyShown, let block = cueFinishBlock(leaving: shown) {
            finishing = finish(block, leaving: shown, at: start, forCue: true)
            return
        }
        if playing.isEmpty {
            playing = queued.removeFirst()
        }
        let beat = playing.removeFirst()
        beatPose = beat.pose
        beatCast = beat.cast
        beatStartedAt = start - enterStart(beat.cast?.stance)
        heldStance = beat.cast?.stance?.name
        if let cast = beat.cast, let stance = cast.stance {
            beatDrawsAt = beatStartedAt + cast.enter + cast.loop + stance.finishCut
            beatEnd = beatDrawsAt
        } else {
            beatEnd = start + beat.seconds
        }
        beatCount += 1
    }

    /// The bow's length: its one-shot's. With no attached avatar there is no bow to time.
    private var bowSeconds: TimeInterval {
        animation?.onceSeconds(for: .bow) ?? 0
    }

    /// Requests the bow once a qualifying turn's sub-agents have all stopped, and ends it after its time on screen.
    private mutating func updateBow(at now: TimeInterval) {
        if let shownSince = bowShownSince, now - shownSince >= bowSeconds {
            bowRequested = false
            bowShownSince = nil
        }
        if bowPending && attachedIsDone && (session?.activeSubagents ?? 0) == 0 {
            bowPending = false
            bowRequested = animation?.animation(for: .bow) != nil
        }
    }

    /// The steady pose the attached session calls for: the bow while one is requested, otherwise the session's own pose. Nil
    /// when the session shows no avatar.
    private func wantedSteady() -> TrackerAvatarPose? {
        guard let steady = TrackerAvatarPose.pose(for: session, catalog: catalog, turnUsedTool: turnUsedTool) else {
            return nil
        }
        return bowRequested ? .bow : steady
    }

    /// Applies the steady pose the session calls for, once nothing with an end is on screen: no beat, finish, enter or bow. Any change
    /// but calling out also waits for the hold and for the queued cues. A loop that leaves plays its finish first, when it has one,
    /// and the new pose shows when the finish ends. Calling out skips the hold and the queue.
    private mutating func applySteady(at now: TimeInterval) {
        steadyWanted = wantedSteady()
        // No talk starts while calling out is wanted: every beat starts through here, so a talk that waits or arrives is dropped.
        if steadyWanted == .callingOut {
            queued.removeAll(where: Self.isTalk)
        }
        guard finishing == nil, beatEnd == nil else {
            return
        }
        if rest != nil {
            // The loop a cue left has finished: calling out, or the cues running out, shows the wanted pose on its enter.
            if (steadyWanted == .callingOut && steadyShown != .callingOut) || !hasBeats {
                rest = nil
                show(steadyWanted, at: now, entering: true)
            }
            return
        }
        guard steadyWanted != steadyShown else {
            return
        }
        if steadyWanted != .callingOut {
            guard !hasBeats, now - steadyShownSince >= TrackerAvatarTiming.holdSeconds else {
                return
            }
        }
        if let blockEnd = steadyBlockEnd, now < blockEnd {
            return
        }
        if let shown = steadyShown, let block = finishBlock(leaving: shown, for: steadyWanted) {
            finishing = finish(block, leaving: shown, at: now, forCue: false)
            return
        }
        show(steadyWanted, at: now)
    }

    /// Ends a finish once its tracks have played, and shows the pose wanted then. The hold already ran before the finish,
    /// so the new pose shows at once, and opens on its enter from the finish's end. The finish left the figure at rest, so even the
    /// pose that finished, if it is wanted again by now, plays its enter again.
    private mutating func endFinish(at now: TimeInterval) {
        decideDraw(at: now)
        guard let finishing, now >= finishing.end else {
            return
        }
        let end = finishing.end
        self.finishing = nil
        slotFreeAt = max(slotFreeAt, end)
        if finishing.forCue {
            rest = finishing
            return
        }
        show(wantedSteady(), at: end, entering: true)
    }

    private func finish(_ block: TrackerAvatarBlock, leaving pose: TrackerAvatarPose, at start: TimeInterval, forCue: Bool) -> Finish {
        let drawsAt = stance(of: pose).map { start + $0.finishCut }
        return Finish(block: block, startedAt: start, forCue: forCue, end: drawsAt ?? start + block.seconds, drawsAt: drawsAt)
    }

    /// Once a finish reaches the part that leaves its stance, it ends there when what follows stands in that stance, and plays on
    /// otherwise: the finish on screen, or a summoning cast's on its beat.
    private mutating func decideDraw(at now: TimeInterval) {
        if let finish = finishing, let drawsAt = finish.drawsAt, now >= drawsAt {
            finishing?.drawsAt = nil
            let next = finish.forCue ? poseAfterCue(at: drawsAt, leftALoop: true) : wantedSteady()
            if stance(of: next)?.name != heldStance {
                heldStance = nil
                finishing?.end = finish.startedAt + finish.block.seconds
            }
        }
        if let drawsAt = beatDrawsAt, let cast = beatCast, now >= drawsAt {
            beatDrawsAt = nil
            if stance(of: poseAfterCue(at: drawsAt, leftALoop: rest != nil))?.name != heldStance {
                heldStance = nil
                beatEnd = beatStartedAt + cast.seconds
            }
        }
    }

    /// The pose that comes on screen when a cue's block ends at `time`: calling out ahead of the queue, else the next beat, else the
    /// steady pose. A loop the cue didn't leave through a finish stays until its hold has run.
    private func poseAfterCue(at time: TimeInterval, leftALoop: Bool) -> TrackerAvatarPose? {
        let wanted = wantedSteady()
        if wanted == .callingOut, steadyShown != .callingOut {
            return wanted
        }
        // No talk starts while calling out is wanted.
        if let next = playing.first ?? queued.first(where: { wanted != .callingOut || !Self.isTalk($0) })?.first {
            return next.pose
        }
        let held = !leftALoop && wanted != .callingOut && time - steadyShownSince < TrackerAvatarTiming.holdSeconds
        return held ? steadyShown : wanted
    }

    /// The pose's stance. Under Reduce Motion nothing plays an enter or a finish, so no pose has one.
    private func stance(of pose: TrackerAvatarPose?) -> TrackerAvatarStance? {
        guard !reducesMotion, let pose else {
            return nil
        }
        return animation?.animation(for: pose)?.stance
    }

    /// How far into its enter a pose in `stance` opens: past the part that takes the stance when the figure stands in it already.
    private func enterStart(_ stance: TrackerAvatarStance?) -> TimeInterval {
        guard let stance, stance.name == heldStance else {
            return 0
        }
        return stance.enterCut + TrackerAvatarTiming.cutMargin
    }

    /// Shows `pose` as the steady pose. `entering` opens it on its enter even when it is the pose shown, as after a finish.
    private mutating func show(_ pose: TrackerAvatarPose?, at time: TimeInterval, entering: Bool = false) {
        let stance = stance(of: pose)
        if pose != steadyShown || entering {
            enterSince = time - enterStart(stance)
        }
        heldStance = stance?.name
        if steadyShown == .summoning, pose != .summoning {
            // The summoning is over (its finish, if any, has played): the spawns that waited on it release now.
            if beatEnd == nil, !hasBeats, !waitingForSummoning.isEmpty {
                slotFreeAt = time
            }
            queued += waitingForSummoning
            waitingForSummoning = []
        }
        steadyShown = pose
        steadyShownSince = time
        if pose == .bow {
            bowShownSince = time
        }
    }

    /// The enter the steady pose plays when it comes on screen: nil when it has none, or under Reduce Motion.
    private var steadyEnter: TrackerAvatarBlock? {
        guard !reducesMotion, let steadyShown else {
            return nil
        }
        return animation?.animation(for: steadyShown)?.enter
    }

    /// How far into an enter the avatar is, while it plays. A summoning cast's enter plays on its cue. The steady pose's enter waits
    /// while a cue or a finish takes the frame, and its clock runs on under them, as the hold's does.
    private func enterElapsed(at now: TimeInterval) -> TimeInterval? {
        guard !reducesMotion else {
            return nil
        }
        if beatPose != nil {
            guard let cast = beatCast, now - beatStartedAt < cast.enter else {
                return nil
            }
            return now - beatStartedAt
        }
        guard finishing == nil, let enter = steadyEnter else {
            return nil
        }
        let elapsed = now - enterSince
        return elapsed < enter.seconds ? elapsed : nil
    }

    /// How far into a finish the avatar is: the steady change's finish, or a summoning cast's finish on its cue. Nil otherwise.
    private func finishElapsed(at now: TimeInterval) -> TimeInterval? {
        if let finishing {
            return now - finishing.startedAt
        }
        if beatPose == nil, let rest {
            // Resting after a cue's finish: the last frame holds until a beat covers it.
            return now - rest.startedAt
        }
        guard !reducesMotion, let cast = beatCast else {
            return nil
        }
        let start = beatStartedAt + cast.enter + cast.loop
        return now >= start ? now - start : nil
    }

    /// When the state next changes on its own, after `now`: a beat ends, a cast on its beat moves to its next phase or to the next
    /// step of its enter or finish, a finish moves to its next step or ends, the hold runs out, the enter moves to its next step or
    /// ends, or the bow's time is up.
    private func nextChange(after now: TimeInterval) -> TimeInterval? {
        var changes: [TimeInterval] = []
        if let beatEnd {
            changes.append(beatEnd)
        }
        if let cast = beatCast {
            let finishStart = beatStartedAt + cast.enter + cast.loop
            changes.append(beatStartedAt + cast.enter)
            changes.append(finishStart)
            // The steps before a shortened enter's start are past, and the beat ends before those of a draw it won't play.
            if !reducesMotion, let summoning = animation?.animation(for: .summoning) {
                changes += (summoning.enter?.changes ?? []).map { beatStartedAt + $0 }
                changes += (summoning.finish?.changes ?? []).map { finishStart + $0 }
            }
        }
        if let finishing {
            changes += finishing.block.changes.map { finishing.startedAt + $0 }
            changes.append(finishing.end)
        } else if steadyWanted != steadyShown {
            changes.append(steadyShownSince + TrackerAvatarTiming.holdSeconds)
        }
        if let enter = steadyEnter {
            changes += enter.changes.map { enterSince + $0 }
            changes.append(enterSince + enter.seconds)
        }
        if let bowShownSince {
            changes.append(bowShownSince + bowSeconds)
        }
        return changes.filter { $0 > now }.min()
    }

    /// The finish a steady change from `shown` to `wanted` plays first, when there is one: the shown pose's own `finish` block, which
    /// only a pose with a loop can have. A bow and calling out are steady changes too, so they wait for the finish. A change to the
    /// same pose isn't a change, and nothing finishes under Reduce Motion.
    private func finishBlock(leaving shown: TrackerAvatarPose, for wanted: TrackerAvatarPose?) -> TrackerAvatarBlock? {
        guard !reducesMotion, let wanted, wanted != shown else {
            return nil
        }
        return animation?.animation(for: shown)?.finish
    }

    /// The finish a cue plays first when it leaves the steady pose `shown`: that pose's own `finish` block. A pose with none is cut at
    /// once, and nothing finishes under Reduce Motion.
    private func cueFinishBlock(leaving shown: TrackerAvatarPose) -> TrackerAvatarBlock? {
        guard !reducesMotion else {
            return nil
        }
        return animation?.animation(for: shown)?.finish
    }

    /// Whether the turn a switch to `session` finds has used a tool: a cast or sub-agents running while the session works, is blocked or
    /// needs input. It is the rule `noteToolUse` applies to a fresh turn, so the pose a switch shows is
    /// `TrackerAvatarPose.pose(for:catalog:turnUsedTool:)` with this value.
    public static func turnUsedToolWhenSwitched(to session: TrackerSession?) -> Bool {
        guard let session else {
            return false
        }
        switch TrackerStatusClassifier.classify(session).kind {
        case .working, .blocked, .needsInput:
            return session.cast != nil || session.activeSubagents > 0
        case .done, .stopped, .error, .idle:
            return false
        }
    }

    /// Whether `session` shows an avatar and is working.
    private func isWorking(_ session: TrackerSession?) -> Bool {
        guard let session, TrackerAvatarPose.pose(for: session, catalog: catalog) != nil else {
            return false
        }
        return TrackerStatusClassifier.classify(session).kind == .working
    }

    /// Whether `session` shows an avatar and has turned done.
    private func isDone(_ session: TrackerSession?) -> Bool {
        guard let session, TrackerAvatarPose.pose(for: session, catalog: catalog) != nil else {
            return false
        }
        return TrackerStatusClassifier.classify(session).kind == .done
    }
}
