# Agent and provider charges in Costs

A single Agent turn can make multiple paid model calls. Each processed
reply goes through the same pricing code as a direct text request, before
decoding the answer. A rejected option that triggers a retry has no charge.
Only the new output can add a search fee. Replayed history, citations,
queries within one search and local tool calls add none.

OpenAI Responses and Chat Completions name their token counters differently.
Use the served model and confirmed tier for each call. Subtract reads and
writes from ordinary input, price writes by lifetime and count reasoning
within output. The search fee stays flat across tiers. Anthropic reports
separate cache and search counters. OpenRouter supplies an inclusive charge.
A compatible server owns its billing units. Only an explicit USD amount can
enter the dollar total. Keep the configured server model in the journal.

Deepgram Nova-3 uses the pay-as-you-go minute rate for the actual transport,
language and enabled options. An incomplete stream has no reliable duration
for pricing. ElevenLabs credits remain separate from dollars.

A subtotal includes priced calls in that currency. Missing evidence leaves
a call unpriced. Historical events have no token breakdown for repricing.
Keep the existing journal and backup formats. No request bodies, credentials
or new account permissions are needed.

Pricing references checked 2027-01-01 include [OpenAI rates](https://developers.openai.com/api/docs/pricing/),
[cache writes](https://developers.openai.com/api/docs/guides/prompt-caching/),
[search actions](https://developers.openai.com/api/docs/guides/tools-web-search/),
[Anthropic rates](https://platform.claude.com/docs/en/about-claude/pricing),
[Anthropic search](https://platform.claude.com/docs/en/agents-and-tools/tool-use/web-search-tool),
[OpenRouter usage](https://openrouter.ai/docs/guides/guides/usage-accounting)
and [Deepgram rates](https://deepgram.com/pricing).
