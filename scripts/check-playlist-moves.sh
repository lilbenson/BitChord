#!/usr/bin/env bash
set -euo pipefail
source_file=custom-overlay/App/BitChord/Features/Collections/CollectionsStore.swift
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Exercise the same pure move planner shipped in the app without starting a simulator.
{
  echo 'enum Planner {'
  sed -n '/^    nonisolated static func reorderMoves(/,/^    }$/p' "$source_file"
  cat <<'SWIFT'
}
func verify(_ source: [String], _ target: [String], maxMoves: Int) {
    guard let moves = Planner.reorderMoves(server: source, final: target) else {
        fatalError("Missing plan")
    }
    precondition(moves.count <= maxMoves)
    var actual = source + ["suffix"]
    for move in moves {
        let entry = actual.remove(at: actual.firstIndex(of: move.entry)!)
        actual.insert(entry, at: actual.firstIndex(of: move.before)!)
    }
    precondition(actual == target + ["suffix"])
}
for count in [2, 56, 200, 534, 535] {
    let source = (0..<count).map { String($0) }
    let indices = [0, 1, 99, 199, 200, count / 2, count - 2, count - 1].filter { $0 < count }
    for from in indices {
        for to in indices {
            var target = source
            let entry = target.remove(at: from)
            target.insert(entry, at: to)
            verify(source, target, maxMoves: 2)
        }
    }
    verify(source, Array(source.reversed()), maxMoves: count - 1)
}
precondition(Planner.reorderMoves(server: ["x","x"], final: ["x","x"]) == nil)
precondition(Planner.reorderMoves(server: ["x",""], final: ["","x"]) == nil)
precondition(Planner.reorderMoves(server: ["x","y"], final: ["x","z"]) == nil)
print("Playlist move checks passed")
SWIFT
} > "$tmp/main.swift"
swift "$tmp/main.swift"
