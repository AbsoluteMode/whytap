# What to keep in a dictated message

The author can reach a decision while speaking. Keep the part intended
for the recipient. For example, a head count matters when asking someone
to choose a room. It may only explain the speaker's own choice when the
request already names a specific room. A reason can also soften a request.
Keep it when removing it would change the relationship or the meaning.

Smart uses short pairs of dictation and intended output to distinguish a
discarded request from the cancellation of an earlier instruction. A normal
reply can pass the original through. A translation always needs full text.

English instructions apply to all input languages. With a nonempty Vocab,
Smart and Edit get spelling guidance and a separate JSON list in the same
request. A matching sound alone is insufficient. A product name can sound
like an ordinary word in the language of the message.

Edit shares its patch rules across Fast and Smart. Instructions depend on
the current recording, prior attempts and whether new speech can be added.
Send the original and current drafts before the new speech. Varying JSON
key order during replay changed which words the model treated as edits.
Only a Smart continuation needs prose instructions. Reusing the standalone
prompt gave the model two output formats. In replay it sometimes appended
a pass marker to a complete patch. For ordinary final Smart continuations
request the text directly. Keep the existing decoder for earlier replies.
Distinguish undoing an edit from telling the recipient to stop an action.
A correction of the current draft cannot license an unrelated rewrite.
The parser, target checks and local Fast append still enforce these limits.

Evaluate pairs that change the recipient's task while keeping the subject
constant. Also compare an abandoned idea with cancellation of an existing
agreement. Check mixed edit and append responses with the actual decoder.
Do not send personal dictation to a benchmark.
