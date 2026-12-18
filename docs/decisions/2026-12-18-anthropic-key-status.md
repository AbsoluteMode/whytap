# Keep Anthropic model permissions separate from key failures

Whytap 2.3.1 recorded every HTTP 403 from the free model list as an empty
balance. Settings then marked the key as rejected for every feature using
that account. The model probe also called a 403 a key problem. A stored
result contains only a status and timestamp, so it cannot establish which
response an individual user received.

The [Anthropic error reference](https://platform.claude.com/docs/en/api/errors)
distinguishes authentication (401), billing (402), permissions (403) and
usage limits (429). Access to the [model list](https://platform.claude.com/docs/en/api/models/list)
and access to a model through Messages can differ.

- A 403 with a structured Anthropic permission error limits catalog access.
  Settings can recover an older credit warning on the next free check. An
  unrecognized 403, network failure or rate limit keeps the previous key
  result and timestamp. A rejected replacement leaves the saved key alone.
- A recheck applies only to the credential it checked. A successful recheck
  can clear a rejection without replacing the key.
- A Messages probe reports access, billing and limit errors separately.
  These outcomes leave the selected route and model verification intact.
  Translation and Meeting notes also report access denial on HTTP 403.

The free check never calls Messages. Claude Code sign-in is independent.
