/// What the Battle Report's list draws, by the same rules as the tracker's.
public enum DashboardListContent: Equatable, Sendable {
    case sessions
    /// No tracker has come yet: a skeleton, since nothing says there are no sessions.
    case loading
    /// The backend does not fit the app, and says so.
    case message(String)
    case empty
}
