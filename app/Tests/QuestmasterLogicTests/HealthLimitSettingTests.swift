import Foundation
import QuestmasterCore

struct HealthLimitSettingTests {
    static func run() {
        stepsRunFrom50KTo1MInIncreasingOrder()
        defaultIsOneOfTheSteps()
        steppingMovesToTheNextStepInTheKeysDirection()
        steppingFromBetweenStepsLandsOnTheNeighbour()
        steppingStopsAtTheEnds()
        labelsShowKAndM()
        requestSendsTheLimitAsANumberAndRefusesNonPositive()
        trackerDecodesTheLimitWithADefault()
        budgetRunsFromOneToTenAndStepsOneAtATime()
        requestSendsEitherSettingAloneAndRefusesBadValues()
        trackerDecodesTheBudgetWithADefault()
        print("HealthLimitSettingTests: all tests passed")
    }

    private static func stepsRunFrom50KTo1MInIncreasingOrder() {
        let steps = HealthLimitSetting.steps
        expect(steps.first == 50_000 && steps.last == 1_000_000, "the steps should run from 50K to 1M")
        expect(steps == steps.sorted() && Set(steps).count == steps.count, "the steps should increase without repeats")
        expect(steps.contains(175_000) && steps.contains(500_000) && steps.contains(550_000) && !steps.contains(525_000), "steps are 25K to 500K, then 50K")
    }

    private static func defaultIsOneOfTheSteps() {
        expect(HealthLimitSetting.steps.contains(HealthLimitSetting.defaultTokens), "the default limit should be a step")
    }

    private static func steppingMovesToTheNextStepInTheKeysDirection() {
        expect(HealthLimitSetting.stepped(from: 250_000, by: 1) == 275_000, "l should step up 25K")
        expect(HealthLimitSetting.stepped(from: 250_000, by: -1) == 225_000, "h should step down 25K")
        expect(HealthLimitSetting.stepped(from: 500_000, by: 1) == 550_000, "above 500K a step is 50K")
        expect(HealthLimitSetting.stepped(from: 550_000, by: -1) == 500_000, "and back down to 500K")
    }

    private static func steppingFromBetweenStepsLandsOnTheNeighbour() {
        expect(HealthLimitSetting.stepped(from: 180_000, by: 1) == 200_000, "up from between steps should reach the next step")
        expect(HealthLimitSetting.stepped(from: 180_000, by: -1) == 175_000, "down from between steps should reach the step below")
        expect(HealthLimitSetting.stepped(from: 10_000, by: 1) == 50_000, "a value under the first step should step up to it")
        expect(HealthLimitSetting.stepped(from: 1_500_000, by: -1) == 1_000_000, "a value past the last step should step down to it")
    }

    private static func steppingStopsAtTheEnds() {
        expect(HealthLimitSetting.stepped(from: 1_000_000, by: 1) == 1_000_000, "no step above 1M")
        expect(HealthLimitSetting.stepped(from: 50_000, by: -1) == 50_000, "no step below 50K")
        expect(HealthLimitSetting.stepped(from: 10_000, by: -1) == 10_000, "a value under the range stays when stepped down")
        expect(HealthLimitSetting.stepped(from: 1_500_000, by: 1) == 1_500_000, "a value over the range stays when stepped up")
    }

    private static func labelsShowKAndM() {
        expect(HealthLimitSetting.label(for: 250_000) == "250K", "250000 should read 250K")
        expect(HealthLimitSetting.label(for: 1_000_000) == "1M", "1000000 should read 1M")
        expect(HealthLimitSetting.label(for: 1_500_000) == "1500K", "a non-whole million should read in K")
        expect(HealthLimitSetting.label(for: 12_345) == "12345", "a non-whole thousand should read as the number")
    }

    private static func requestSendsTheLimitAsANumberAndRefusesNonPositive() {
        do {
            let request = try ServeMutationRequests.healthSettings(contextLimitTokens: 300_000)
            let data = request.jsonObject(id: "x")["data"] as? [String: Any]
            expect(request.method == "health.settings" && data?["context_limit_tokens"] as? Int == 300_000, "the request should send context_limit_tokens as a number")
        } catch {
            fail("a positive limit should build a request: \(error)")
        }
        for bad in [0, -1] {
            expect((try? ServeMutationRequests.healthSettings(contextLimitTokens: bad)) == nil, "a limit of \(bad) should be refused")
        }
    }

    private static func budgetRunsFromOneToTenAndStepsOneAtATime() {
        expect(HealthBudgetSetting.range == 1...10 && HealthBudgetSetting.range.contains(HealthBudgetSetting.defaultContexts), "the budget should run 1 to 10 and include its default")
        expect(HealthBudgetSetting.defaultContexts == 4, "the default budget should be four contexts")
        expect(HealthBudgetSetting.stepped(from: 4, by: 1) == 5 && HealthBudgetSetting.stepped(from: 4, by: -1) == 3, "a step is one context")
        expect(HealthBudgetSetting.stepped(from: 10, by: 1) == 10 && HealthBudgetSetting.stepped(from: 1, by: -1) == 1, "the ends stay put")
        expect(HealthBudgetSetting.stepped(from: 0, by: 1) == 1 && HealthBudgetSetting.stepped(from: 12, by: -1) == 10, "a value outside the range steps back to its nearest end")
        expect(HealthBudgetSetting.stepped(from: 12, by: 1) == 12 && HealthBudgetSetting.stepped(from: 0, by: -1) == 0, "a value outside the range stays when stepped away")
    }

    private static func requestSendsEitherSettingAloneAndRefusesBadValues() {
        do {
            let budget = try ServeMutationRequests.healthSettings(budgetContexts: 6)
            expect(budget.method == "health.settings" && budget.numbers == ["budget_contexts": 6], "a budget alone should send budget_contexts only")
            let both = try ServeMutationRequests.healthSettings(contextLimitTokens: 175_000, budgetContexts: 6)
            expect(both.numbers == ["context_limit_tokens": 175_000, "budget_contexts": 6], "both should be sent together")
        } catch {
            fail("a valid budget should build a request: \(error)")
        }
        for bad in [0, 11, -1] {
            expect((try? ServeMutationRequests.healthSettings(budgetContexts: bad)) == nil, "a budget of \(bad) should be refused")
        }
        expect((try? ServeMutationRequests.healthSettings()) == nil, "a request that sets nothing should be refused")
        expect((try? ServeMutationRequests.healthSettings(contextLimitTokens: 100_000, budgetContexts: 0)) == nil, "a bad budget should refuse the whole request")
    }

    private static func trackerDecodesTheBudgetWithADefault() {
        do {
            let decoder = JSONDecoder()
            let saved = try decoder.decode(TrackerSnapshot.self, from: Data(#"{"health_budget_contexts":7}"#.utf8))
            expect(saved.healthBudgetContexts == 7, "a tracker's health_budget_contexts should decode")
            let absent = try decoder.decode(TrackerSnapshot.self, from: Data("{}".utf8))
            expect(absent.healthBudgetContexts == HealthBudgetSetting.defaultContexts, "a tracker without health_budget_contexts should read as the default")
        } catch {
            fail("the tracker failed to decode health_budget_contexts: \(error)")
        }
    }

    private static func trackerDecodesTheLimitWithADefault() {
        do {
            let decoder = JSONDecoder()
            let saved = try decoder.decode(TrackerSnapshot.self, from: Data(#"{"health_limit_tokens":400000}"#.utf8))
            expect(saved.healthLimitTokens == 400_000, "a tracker's health_limit_tokens should decode")
            let absent = try decoder.decode(TrackerSnapshot.self, from: Data("{}".utf8))
            expect(absent.healthLimitTokens == HealthLimitSetting.defaultTokens, "a tracker without health_limit_tokens should read as the default")
        } catch {
            fail("the tracker failed to decode health_limit_tokens: \(error)")
        }
    }
}

extension HealthLimitSettingTests {
    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            fail(message)
        }
    }

    private static func fail(_ message: String) -> Never {
        fputs("HealthLimitSettingTests failed: \(message)\n", stderr)
        Foundation.exit(1)
    }
}
