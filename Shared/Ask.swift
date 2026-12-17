import Foundation

/// Something a question found, with what makes it noise.
struct AnswerItem: Identifiable, Equatable, Sendable {
    let id: String
    /// Nil when the node couldn't be matched to the index.
    let nodeID: String?
    let label: String
    /// Such as `method`, or empty when the node couldn't be matched.
    let kind: String
    let path: String
    let location: String
    let project: String
    let isGenerated: Bool
    let isMissingFile: Bool
    let isHidden: Bool

    var isNoise: Bool { isGenerated || isMissingFile }
}

extension GraphScene {
    /// An answer drawn as a constellation: the question in the centre, the projects it reached,
    /// and the returned nodes behind them.
    static func answer(question: String, items: [AnswerItem], scheme: ProjectScheme = ProjectScheme(singleRepoName: nil)) -> GraphScene {
        let title = question.count > 48 ? String(question.prefix(47)) + "…" : question
        var builder = ConstellationBuilder(
            centre: SceneNode(
                id: GraphScene.ringCenterID,
                label: title,
                value: max(items.count, 1),
                group: -1,
                ghost: false,
                ring: 0,
                unit: "nodes found"
            ),
            membersPerProject: 30,
            scheme: scheme
        )
        builder.addByProject(items.map { item in
            ConstellationItem(
                id: item.id,
                label: item.label,
                project: item.project,
                value: 1,
                isNoise: item.isNoise,
                isHidden: item.isHidden
            )
        })
        return builder.scene
    }
}
