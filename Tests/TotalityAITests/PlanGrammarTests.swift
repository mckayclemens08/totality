import Foundation
import Testing
import llama
@testable import TotalityAI

@Suite("Ask planner grammar")
struct PlanGrammarTests {
    @Test func grammarParsesAndListsEveryPlannerTool() throws {
        let grammar = PlanGrammar.gbnf
        #expect(grammar.hasPrefix("root ::="))

        // The native parser checks rule balance, definitions, and the root without a model.
        // A vocabulary is only needed when applying the sampler to tokens.
        let sampler = try LlamaRunner.makeSampler(vocab: nil, grammar: grammar)
        defer { llama_sampler_free(sampler) }
        #expect(samplerNames(sampler) == ["penalties", "grammar", "top-k", "top-p", "temp", "dist"])

        let toolRule = try #require(grammar.split(separator: "\n").first { $0.hasPrefix("tool ::= ") })
        let tools = toolRule.dropFirst("tool ::= ".count).components(separatedBy: " | ")
        let expected = [
            "reply_email", "draft_email", "draft_message", "add_task", "complete_task", "reschedule_task",
            "create_event", "move_event", "delete_event", "save_note", "schedule_review", "watch_reply",
            "set_alarm", "start_timer", "queue_track", "draft_post",
            "find_group_time", "request_group_update", "ask_group_sources", "save_bookmark", "clarify",
        ]
        #expect(tools == expected.map { #""\""# + $0 + #"\"""# })
    }

    @Test func nilGrammarKeepsTheOriginalSamplerChain() throws {
        let sampler = try LlamaRunner.makeSampler(vocab: nil, grammar: nil)
        defer { llama_sampler_free(sampler) }
        #expect(samplerNames(sampler) == ["penalties", "top-k", "top-p", "temp", "dist"])
    }

    @Test func malformedGrammarThrowsInsteadOfAddingANilSampler() {
        do {
            let sampler = try LlamaRunner.makeSampler(vocab: nil, grammar: "root ::= (")
            llama_sampler_free(sampler)
            Issue.record("The malformed grammar was accepted.")
        } catch LlamaError.invalidGrammar {
            // Expected.
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private func samplerNames(_ sampler: UnsafeMutablePointer<llama_sampler>) -> [String] {
        (0..<llama_sampler_chain_n(sampler)).map { index in
            String(cString: llama_sampler_name(llama_sampler_chain_get(sampler, index)))
        }
    }
}
