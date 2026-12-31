import AsterKit
import Foundation

// Repeating what worked. The same executor, reviews and checks as any other step; what does not go
// as it did is handed to the model with what was already done.
extension FlowRun {
    func recipe(for text: String) async -> (recipe: Recipe, slots: [String])? {
        guard services.configuration.learns, !caller.exposed, let known = try? await services.recipes.recipes(), !known.isEmpty else { return nil }
        return RecipeBook.match(text, in: known, front: await services.driver.frontmost()?.bundleID)
    }

    /// Returns what went wrong, or nil.
    mutating func replay(_ recipe: Recipe, _ slots: [String]) async throws -> StepOutcome? {
        var recipe = recipe, problem: StepOutcome?
        for (i, item) in recipe.steps.enumerated() {
            var origin = origin(.recipe)
            origin.exposed = caller.exposed || !recipe.saved
            origin.anchor = item.anchor; origin.app = item.opensSomething ? nil : item.app
            guard let report = try await take(item.filled(with: slots), origin) else { break }
            switch report.outcome {
            case .refused: return report.outcome
            case .failed: problem = report.outcome
            // It left a trace when it was learned: without one, the next steps would be blind.
            case .unverified(let why): if item.verb != "key" { problem = .failed(why) }
            default: if let old = item.anchor, var anchor = done.last?.anchor {
                    if old.section.isEmpty { anchor.section = "" }
                    recipe.steps[i].anchor = anchor
                }
            }
            if problem != nil { break }
        }
        recipe.updated = Date()
        if problem == nil { recipe.successes += 1; recipe.failures = 0 } else {
            recipe.failures += 1
            if recipe.failures >= RecipeBook.patience { recipe.state = .retired }
        }
        try? await services.recipes.save(recipe)
        return problem
    }

    /// Keeps a task that a model solved, for the next time.
    func learn() async {
        guard services.configuration.learns, !caller.exposed, caller.autonomy == nil, wroteModel, !asked, let new = RecipeBook.learn(command, done) else { return }
        let old = try? await services.recipes.recipes().first { $0.pattern == new.pattern }
        let recipe = old.map { RecipeBook.merge(new, into: $0) } ?? new
        guard (try? await services.recipes.save(recipe)) != nil else { return }
        if recipe.state == .active, old?.state != .active { emit(.learned(recipe)) }
    }
}
