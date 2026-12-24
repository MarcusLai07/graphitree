import Foundation

// Checks for moving Claude's notes into Graphitree's folder and putting them back, on made-up repos
// and a made-up home. Called from main.swift.

func notesMoveChecks() throws {
    let made = try MadeUpNotes()
    try made.project("work/shop")
    check(made.folders().isEmpty, "notes move: a made-up home starts with no notes")
}
