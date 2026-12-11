"use strict";

// Claude Code marks reasoning requests in a field that this Codex chat endpoint
// does not interpret. Pin a bounded reasoning effort and keep enough completion
// tokens for the reasoning phase to finish before the visible answer or tool call.
module.exports = class CodexRouterTransformer {
  constructor(options = {}) {
    this.name = "codex-model";
    this.reasoningEffort = options.reasoning_effort || "medium";
    this.minMaxTokens = Number(options.min_max_tokens || 4096);
  }

  transformRequestIn(body) {
    if (!body || typeof body !== "object") return body;

    body.reasoning_effort = this.reasoningEffort;
    if (!Number.isInteger(body.max_tokens) || body.max_tokens < this.minMaxTokens) {
      body.max_tokens = this.minMaxTokens;
    }

    // These are Anthropic/provider-specific hints. The OpenAI chat endpoint uses
    // reasoning_effort above; leaving them in can make providers reject the call.
    delete body.reasoning;
    delete body.thinking;
    delete body.enable_thinking;
    return body;
  }
};
