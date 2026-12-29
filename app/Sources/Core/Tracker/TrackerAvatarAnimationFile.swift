import Foundation

extension TrackerAvatarAnimation {
    struct File: Decodable {
        let version: Int
        let scale: Double?
        let entrance: Entrance?
        let idle: Idle?
        let fidgets: [String: Fidget]?
        let poses: [String: Pose]

        /// A fidget is its figure's `[frame, seconds]` steps, or an object with those as `character` and optional `behind` and `front`
        /// tracks for its own effect layers. A file with the plain list reads as before.
        struct Fidget: Decodable {
            let character: [TrackerAvatarStep]
            let behind: [TrackerAvatarStep]?
            let front: [TrackerAvatarStep]?

            enum CodingKeys: String, CodingKey {
                case character, behind, front
            }

            init(from decoder: Decoder) throws {
                if let container = try? decoder.container(keyedBy: CodingKeys.self) {
                    character = try container.decode([TrackerAvatarStep].self, forKey: .character)
                    behind = try container.decodeIfPresent([TrackerAvatarStep].self, forKey: .behind)
                    front = try container.decodeIfPresent([TrackerAvatarStep].self, forKey: .front)
                } else {
                    character = try decoder.singleValueContainer().decode([TrackerAvatarStep].self)
                    behind = nil
                    front = nil
                }
            }
        }

        struct Entrance: Decodable {
            let tick: Double
            let origin: [Int]?
            let parts: [String: [Step?]]
            let behind: [String?]
            let front: [String?]

            struct Step: Decodable {
                let image: String?
                let dx: Int?
                let dy: Int?
                let rect: [Int]?
            }
        }

        struct Idle: Decodable {
            let eyeRow: Int?
            let eyeColumns: [Int]?
            let lidColour: String?
            let blink: Bool?
            let lidPixels: [[Int]]?
            let breathing: Breathing?
            let behind: [TrackerAvatarStep]?
            let front: [TrackerAvatarStep]?
            let characterAt: Pixel?

            enum CodingKeys: String, CodingKey {
                case characterAt = "character_at"
                case behind, front
                case eyeRow = "eye_row"
                case eyeColumns = "eye_columns"
                case lidColour = "lid_colour"
                case blink, breathing
                case lidPixels = "lid_pixels"
            }

            struct Breathing: Decodable {
                let resumeFrame: String
                let frames: [Frame]

                enum CodingKeys: String, CodingKey {
                    case resumeFrame = "resume_frame"
                    case frames
                }

                struct Frame: Decodable {
                    let file: String
                    let seconds: TimeInterval
                    let eyeRow: Int?
                    let eyeColumns: [Int]?
                    let lidPixels: [[Int]]?

                    enum CodingKeys: String, CodingKey {
                        case file, seconds
                        case eyeRow = "eye_row"
                        case eyeColumns = "eye_columns"
                        case lidPixels = "lid_pixels"
                    }

                    /// Its seconds are divided by the decoder's playback speed, like a step's.
                    init(from decoder: Decoder) throws {
                        let container = try decoder.container(keyedBy: CodingKeys.self)
                        file = try container.decode(String.self, forKey: .file)
                        seconds = try container.decode(TimeInterval.self, forKey: .seconds) / TrackerAvatarStep.speed(of: decoder)
                        eyeRow = try container.decodeIfPresent(Int.self, forKey: .eyeRow)
                        eyeColumns = try container.decodeIfPresent([Int].self, forKey: .eyeColumns)
                        lidPixels = try container.decodeIfPresent([[Int]].self, forKey: .lidPixels)
                    }
                }
            }
        }

        struct Pixel: Decodable {
            let x: Int
            let y: Int
        }

        struct Bubble: Decodable {
            let x: Int
            let y: Int
            let tail: TrackerAvatarBubbleTail?
        }

        struct Pose: Decodable {
            let footRow: Int
            let bodyColumn: Int
            let loop: [String: [TrackerAvatarStep]]?
            let enter: [String: [TrackerAvatarStep]]?
            let finish: [String: [TrackerAvatarStep]]?
            let once: [String: [TrackerAvatarStep]]?
            let strikeFrame: Int?
            let bubble: Bubble?
            let stance: String?
            let stanceEnterSteps: Int?
            let stanceFinishSteps: Int?

            enum CodingKeys: String, CodingKey {
                case footRow = "foot_row"
                case bodyColumn = "body_column"
                case strikeFrame = "strike_frame"
                case stanceEnterSteps = "stance_enter_steps"
                case stanceFinishSteps = "stance_finish_steps"
                case loop, enter, finish, once, bubble, stance
            }
        }
    }
}
