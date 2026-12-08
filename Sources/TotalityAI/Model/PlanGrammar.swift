/// Output format for the Ask planning prompt. Tool names are the planner's wire names.
public enum PlanGrammar {
    public static let gbnf = #"""
        root ::= "[" ws (step ("," ws step)*)? "]"
        step ::= "{" ws "\"tool\"" ws ":" ws tool ws "," ws "\"args\"" ws ":" ws args ws "}" ws
        tool ::= "\"move_event\"" | "\"draft_message\"" | "\"add_task\"" | "\"create_event\"" | "\"save_note\"" | "\"draft_post\"" | "\"set_alarm\"" | "\"schedule_review\"" | "\"watch_reply\"" | "\"find_time\"" | "\"clarify\""
        args ::= "[" ws (string ws ("," ws string ws)*)? "]"
        string ::= "\"" char* "\""
        char ::= [^"\\\x00-\x1F] | "\\" (["\\/bfnrt] | "u" [0-9a-fA-F]{4})
        ws ::= [ \t\n\r]*
        """#
}
