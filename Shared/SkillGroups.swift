import Foundation

/// The skills as Workflow › Skills lists them: each once, at the first place that uses it.
enum SkillGroups {
    enum Place: Hashable, Sendable {
        case station(String), always, none
    }

    struct Entry: Equatable, Identifiable, Sendable {
        let skill: PlaybookSkill
        /// Where else it's used, in words, such as "Build" or "all work".
        var also: [String] = []
        var id: UUID { skill.id }
    }

    struct Group: Equatable, Identifiable, Sendable {
        let place: Place
        let title: String
        var skills: [Entry] = []
        /// Named here too, but listed at an earlier place.
        var again: [String] = []
        /// Named here, but there's no such skill.
        var missing: [String] = []
        var id: Place { place }
        /// Every name the workflow has here, whether it's listed here or not.
        var names: Set<String> = []
    }

    /// The stations in their order, then the skills for all work, then those on no station, when there are any.
    static func of(_ workflow: Workflow, skills: [PlaybookSkill]) -> [Group] {
        let byName = Dictionary(skills.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })

        let places: [(place: Place, title: String, short: String, names: [String])] =
            workflow.stations.map { (.station($0.id), $0.name.isEmpty ? "Untitled" : $0.name, $0.name, $0.skills) }
            + [(.always, "For all work", "all work", workflow.always)]
        var first: [UUID: (group: Int, entry: Int)] = [:]
        var groups: [Group] = []
        for (index, place) in places.enumerated() {
            var group = Group(place: place.place, title: place.title, names: Set(place.names))
            for name in place.names {
                guard let skill = byName[name] else { group.missing.append(name); continue }
                if let at = first[skill.id] {
                    group.again.append(name)
                    if at.group < index { groups[at.group].skills[at.entry].also.append(place.short) }
                } else {
                    first[skill.id] = (index, group.skills.count)
                    group.skills.append(Entry(skill: skill))
                }
            }
            groups.append(group)
        }
        var rest = Group(place: .none, title: "On no station")
        for skill in skills where first[skill.id] == nil { rest.skills.append(Entry(skill: skill)) }
        if !rest.skills.isEmpty { groups.append(rest) }
        if let name = workflow.team.leadSkill, let lead = byName[name] {
            for group in groups.indices {
                if let entry = groups[group].skills.firstIndex(where: { $0.id == lead.id }) { groups[group].skills[entry].also.append("the lead") }
            }
        }
        return groups
    }
}
