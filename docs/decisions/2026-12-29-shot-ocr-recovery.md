# Recover Shot text recognition without restarting Whytap

A successful launch warmup did not keep Vision healthy for the lifetime of
the app. During one incident, thirteen fresh requests in the same process
failed to create a precompiled operation (E5RT error 13). A fresh process
could recognize text again. The underlying cause remains uncertain.

On a recognition error, Copy text retries once with the existing signed
`whytap-shot-ocr` helper. The helper starts with fresh Vision state and uses
the same accurate recognition settings. It receives only the edited crop
over a pipe, after the same dark-background normalization. No second capture,
temporary file or clipboard exchange is needed. A cold helper can take time
to load the model. Its existing deadline and cancellation handling apply.

A successful empty result stays empty. Cancelling the request skips recovery.
If the helper fails too, the editor stays open and the clipboard is unchanged.
Each new copy starts with the normal in-process request so recovery requires
no persistent switch or background monitoring.
