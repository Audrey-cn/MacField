import Foundation
import Network

/// One complete browser snapshot. Never carry endpoints or capabilities across callbacks.
struct LanPeerIndex {
    struct Row {
        let name: String
        let endpoint: NWEndpoint
        let txt: NWTXTRecord?
        let ambiguous: Bool
        let hideInfo: Bool
        let canReceive: Bool
        let canExtend: Bool
    }
    let rows: [Row]

    init(_ results: Set<NWBrowser.Result>, displays: Bool, localName: String, localID: String) {
        self.init(records: results.map { result in
            if case .bonjour(let txt) = result.metadata { return (result.endpoint, txt) }
            return (result.endpoint, nil)
        }, displays: displays, localName: localName, localID: localID)
    }

    private enum Identity: Hashable {
        case instance(String)
        case legacy(String)
    }
    private struct Record {
        let name: String
        let endpoint: NWEndpoint
        let txt: NWTXTRecord?
        let identity: Identity
    }

    init(records: [(NWEndpoint, NWTXTRecord?)], displays: Bool, localName: String, localID: String) {
        let entries = records.compactMap { endpoint, txt -> Record? in
            guard case .service(let name, _, _, _) = endpoint else { return nil }
            let host = displays ? name.components(separatedBy: " · ")[0] : name
            let identity: Identity
            if let id = txt?["instance"], !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard id != localID else { return nil }
                identity = .instance(id)
            } else {
                guard host != localName else { return nil }
                identity = .legacy(name)
            }
            return Record(name: name, endpoint: endpoint, txt: txt, identity: identity)
        }
        // Check every announcement, including peers not accepting invitations.
        // A response from one interface cannot establish who owns a namesake.
        let byName = Dictionary(grouping: entries, by: { $0.name.lowercased() })
        let conflicts = Set(byName.compactMap { name, group -> String? in
            guard group.count > 1 else { return nil }
            if case .legacy = group[0].identity { return name }
            return group.contains { $0.identity != group[0].identity } ? name : nil
        })
        let grouped = Dictionary(grouping: entries, by: { $0.identity })
        rows = grouped.values.map { group in
            // Prefer an unambiguous alias when Bonjour has renamed a service.
            let safe = group.filter { !conflicts.contains($0.name.lowercased()) }
            let candidates = safe.isEmpty ? group : safe
            let chosen = candidates.min {
                if $0.name != $1.name { return $0.name < $1.name }
                return $0.endpoint.debugDescription < $1.endpoint.debugDescription
            }!
            let architectures = Set(group.compactMap { $0.txt?["arch"] })
            let ambiguous = safe.isEmpty || architectures.count > 1
            let hideInfo = ambiguous || Set(group.map { $0.txt?["kind"] }).count > 1
            let receive = !displays && !ambiguous && candidates.allSatisfy { $0.txt?["receive"] == "1" }
            var txt = chosen.txt
            // Empty ID is legacy. It must never link a direct card to an invitation.
            if case .legacy = chosen.identity { txt?.removeEntry(key: "instance") }
            let extend = receive && txt?["instance"] != nil && candidates.allSatisfy { $0.txt?["extend"] == "XE1" }
            if !candidates.allSatisfy({ $0.txt?["audio"] == "1" }) { txt?.removeEntry(key: "audio") }
            if !candidates.allSatisfy({ $0.txt?["pcm"] == "2" }) { txt?.removeEntry(key: "pcm") }
            return Row(name: chosen.name, endpoint: chosen.endpoint, txt: txt,
                       ambiguous: ambiguous, hideInfo: hideInfo, canReceive: receive, canExtend: extend)
        }.sorted { $0.name < $1.name }
    }
}
