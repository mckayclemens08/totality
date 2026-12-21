/// Output format for the Ask planning prompt. Tool names are the planner's wire names.
public enum PlanGrammar {
    /// Keep the grammar and planner in lockstep, including Groups reviews and Web bookmarks.
    static let toolRule = AIPlanner.tools.map { #""\""# + $0 + #"\"""# }.joined(separator: " | ")

    public static var gbnf: String { grammar }
    private static let grammar = #"""
        root ::= "[" ws (step ("," ws step)*)? "]"
        step ::= "{" ws "\"tool\"" ws ":" ws tool ws "," ws "\"args\"" ws ":" ws args ws "}" ws
        tool ::= \#(toolRule)
        args ::= "[" ws (string ws ("," ws string ws)*)? "]"
        string ::= "\"" char* "\""
        char ::= [^"\\\x00-\x1F] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4})
        ws ::= [ \t\n\r]*
        """#
}
