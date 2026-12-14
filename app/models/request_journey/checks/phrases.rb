module RequestJourney
  module Checks
    # English cues for a specific edit. Keep ambiguous typography, tone,
    # numbering and mentions of AI out of the decision.
    module Phrases
      GAP = /
        (?:\[ | < | \{) [ \t]*
        (?:
          (?:insert|specify|enter|replace)\s+[^\]\n>}]{1,60} |
          your\s+(?:(?:full\s+)?name|(?:email\s+)?address) |
          (?:authority|council|public\s+body)\s+name |
          name\s+of\s+(?:the\s+)?(?:authority|council|public\s+body) |
          (?:start|end)\s+date | date\s+range | dd\/mm\/yyyy
        )
        [ \t]*(?:\] | > | \})
      /ix

      # A broken citation in an email, not a judgement about the source.
      CITATION = /\uE200cite\uE202|:contentReference\[oaicite:\d+\]/i
      REQUEST = /
        (?:foia?|eir|freedom\s+of\s+information(?:\s+\(foi\))?)\s+request\b
      /ix
      INSTRUCTION = /
        ^[ \t*#]*(?:(?:can\s+you|could\s+you|i\s+need\s+you\s+to)\s+)?
        (?:please\s+)?(?:write|draft|compose|generate|turn\s+this\s+into)
        (?:\s+me)?\s+(?:a|an)
        \s+(?:[\w-]+\s+){0,4}#{REQUEST}
      /ix
      INTRODUCTION = /
        ^[ \t*#]*(?:(?:sure|certainly|of\s+course|absolutely)[!.,:\s–—-]+)?
        (?:here(?:['’]s|\s+is)|below\s+is)\s+(?:a|an|your)\s+
        (?:
          (?:[\w-]+\s+){0,3}(?:draft|template|revised\s+version)
          \s+(?:of\s+your\s+)?(?:#{REQUEST}|request\b|you\s+can\b) |
          (?:[\w-]+\s+){0,3}#{REQUEST}\s+(?:you\s+can|for\s+you)\b
        )
      /ix
      CHAT_REPLY = /
        ^[ \t*#]*(?:
          as\s+an\s+ai\s+language\s+model\b |
          you\s+can\s+copy\s+and\s+paste\s+(?:this|the\s+following)
          \s+into\s+(?:(?:the|your|an?)\s+)?(?:foi\s+portal|e-?mail)\b |
          (?:would\s+you|let\s+me\s+know\s+if\s+you(?:['’]d|\s+would))
          \s+like\s+me\s+to\s+(?:tailor|rewrite|revise|adapt|
                                 make\s+it\s+more\s+formal)\b
        )
      /ix

      # Only inside the editable middle, where the site adds both ends.
      LETTER = /
        \A(?:dear[ \t]+[^\n]{1,100}[,:][ \t]*\n | [*]*subject:[*]*[^\n]*\n) |
        ^yours\s+(?:sincerely|faithfully),?[ \t]*(?:\n+[^\n]+)?\z
      /ix

      # "For my records" can explain why someone wants a public document.
      # Require a direct request for an otherwise unqualified file or record.
      PERSONAL = /
        \b(?:
          (?:my|our)\s+(?:own\s+)?(?:personal\s+(?:data|information|details) |
            subject\s+access | (?:medical|health|police|social\s+care|care|
              school|hospital|custody|personnel|case|complaint)\s+
            (?:records?|files?)
            (?!\s+(?:show|say|indicate|suggest)\b)) |
          (?:cop(?:y|ies)\s+of|access\s+to|request(?:ing)?|need|want|
            would\s+like|(?:send|provide|supply|show|give|release|disclose)
            (?:\s+me)?)\s+(?:all\s+(?:of\s+)?)?
            my\s+(?:own\s+)?(?:records?|files?) |
          (?:information|data|records?|files?|documents?|notes?|e-?mails?|
            correspondence)\s+(?:that\s+)?
            (?:you\s+hold\s+|held\s+|you\s+have\s+)?
            (?:about|on|relating\s+to|concerning|regarding)\s+(?:me|myself) |
          cop(?:y|ies)\s+of\s+my\s+(?:data|notes) |
          cctv(?:\s+footage)?\s+of\s+(?:me|myself)
        )\b
      /ix

      OWN_CASE = /
        \b(?:records?|notes|documents?|correspondence|details|
          information|files?)
        \s+(?:made\s+)?(?:of|about|on|for|relating\s+to|concerning|regarding)
        \s+my\s+(?:own\s+)?(?:case|file|account|claim|application|complaint|
        appeal|tenancy|benefits?|dismissal|grievance|son|daughter|children|
        child|planning\s+application|pcn|parking\s+ticket|arrest|conviction|
        treatment)\b
      /ix

      # Asking for copies alone says nothing about the breadth of the ask.
      COLLECTION = /
        \b(?:
          (?:all|any|every)\s+(?:\w+\s+){0,3}
            (?:correspondence|communications?(?!\s+(?:staff|team|officers?)\b)|
               e-?mails?|messages?|teams\s+chats?|
               whatsapps?|memos?|memoranda|briefings?|minutes) |
          (?:any\s+and\s+all|each\s+and\s+every)\s+
            (?:records?|documents?|files?) |
          all\s+(?:records|documents|files)\b[^.!?;\n]{0,90}
            (?:including\s+but\s+not\s+limited|in\s+all\s+formats) |
          everything\s+(?:you\s+hold|held)\s+(?:on|about|relating\s+to)
        )\b
      /ix
      EXCLUSION = /
        \b(?:(?:not|don['’]t)\s+(?:want|need|seek|require|request|include|
          asking|seeking|requesting|send|supply|provide)|remove|redact|exclude|
          (?:policy|rules?|guidance)\s+(?:for|on|about))\b
      /ix
      COUNT_OR_POLICY = /
        \b(?:how\s+many|
          (?:number|count|proportion|percentage|fraction|total)\s+of|
          retain|whether)\b
      /ix
      DELIVERY = /\A\s+(?:should|must)\s+be\s+sent\b/i
      DATED = /
        \bon\s+\d{1,2}(?:[.\/-]\d{1,2}[.\/-]\d{2,4}|
          \s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*)
        \b
      /ix
      NEW_EXPLANATION = /
        \A(?:why\s+did\s+(?:you|the\s+council)\b |
          please\s+(?:explain\s+why\s+you|
            (?:provide|give\s+me)\s+your\s+opinion|
            (?:write|prepare|carry\s+out)\s+a\s+new\s+(?:report|analysis))\b)
      /ix
      # A "why" question can be context for a perfectly specific request.
      RECORD_REQUEST = /
        \b(?:send|supply|provide|disclose|release)\s+(?:\w+\s+){0,3}
        (?:reports?|records?|minutes|decision|documents?|recorded\s+reasons)\b
      /ix

      module_function

      def drafting?(text)
        INSTRUCTION.match?(text) || INTRODUCTION.match?(text) ||
          CHAT_REPLY.match?(text)
      end

      # Treat document titles as references. Keep exclusions local to one
      # clause so "How many ...? Also send all emails" still gets advice.
      def clauses(fields)
        fields.flat_map do |text|
          # Avoid allocating a string for every sentence of a long paste
          # unless there is a possible match to put in context.
          next [] unless PERSONAL.match?(text) || OWN_CASE.match?(text) ||
                         COLLECTION.match?(text)

          text.gsub(/["“][^"”\n]{1,120}["”]|‘[^’\n]{1,120}’/, ' ').
            split(/[.!?;]+|\band\s+(?=(?:please\s+)?(?:send|give|provide)\b)/i)
        end
      end

      def asks_for?(parts, pattern)
        parts.any? do |part|
          match = part.match(pattern)
          # The match itself can include the verb in "do not send my records".
          match && !EXCLUSION.match?(part[...match.end(0)])
        end
      end

      def broad?(part)
        match = part.match(COLLECTION)
        return false unless match
        return false if EXCLUSION.match?(match.pre_match) ||
                        COUNT_OR_POLICY.match?(match.pre_match) ||
                        DELIVERY.match?(match.post_match)

        !(DATED.match?(part) && /\b(?:between|from|meeting)\b/i.match?(part))
      end
    end
  end
end
