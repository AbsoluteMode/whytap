# Keep the full release tail and send speech during it

Realtime Drop keeps the 140 ms silence hold, the 450 ms capture bound and
the 600 ms failsafe. A shorter hold after an earlier pause missed a synthetic
syllable starting 100 ms after release. Counting quiet samples inside a mixed
buffer also moved the stop ahead of speech after a longer gap.

The cap requires 450 ms of buffers and 450 ms since release on the input
timeline. A 93 ms buffer ending 6 ms after Stop used to spend 87 ms of that
budget on earlier speech. Five buffers then stopped a word at 378 ms.
Use the tap timestamp plus buffer duration, bounded by callback time.
Missing input timestamps fall back to callback time. A long word can
therefore receive another buffer. At the original packet limit send all
complete sample pairs, keeping any odd sample for the next input.
Ordinary silence detection is unchanged.

On Stop the 16 kHz chunker publishes complete 40 ms blocks already pending,
then groups new blocks by tap callback. The 640-sample unit divides the
normal 1,920-sample packet and keeps intermediate boundaries even for
resampling. Only the short release tail can generate additional sends.
The gate still receives the original input buffers. Its last buffer and
remainder join the sender queue before engine teardown. The final drain
alone closes the stream, including late arrivals. Recovery receives the
same PCM16 bytes in order. Earlier queueing need not improve provider
response time on a busy connection.

For regular realtime Drop into an already focused app, check the plain
text and transient marker types on the written generation without reading
the promised payload. Keep a 40 ms asynchronous wait for publication and
early readers. Use 80 ms for uncertain publication, focus changes, held
modifiers, rich text and Edit. Preserve all recipient and ownership checks,
12 ms key gaps, read-based restoration and the no-reader timeout.

The two-process check used a named pasteboard, synthetic text, simulated
key timing and immediate or delayed readers. The check covers publication
and reading. Actual editor acceptance and provider latency require live
dictations.
