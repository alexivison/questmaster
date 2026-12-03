import Foundation

/// A project's settings page title, a breadcrumb: a back arrow, then "Projects - <name>". The arrow and "Projects" both go back
/// to the Projects list, and the name is the project's effective name, as the list shows it.
public struct ProjectPageTitle: Equatable {
    /// The link back to the Projects list, the text the page shows before the name.
    public static let backLabel = "Projects"
    /// The text between the link and the name.
    public static let separator = " - "

    public let projectName: String

    public init(projectName: String) {
        self.projectName = projectName
    }

    /// The breadcrumb as one line, for a reader that cannot show the link apart.
    public var text: String {
        Self.backLabel + Self.separator + projectName
    }
}
