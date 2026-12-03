# frozen_string_literal: true

# Standalone unit test suite (Minitest) for discourse-cyberforums-ai-native v0.2.0.
# Covers Tool 4 (TopVotedRequests), Tool 5 (BugPulse), Redactor, ProposalBuilder,
# CocobookClient, and strict public/private data isolation without requiring Rails boot.

require_relative "support/v02_test_helper"
require_relative "v02_unit/redactor_and_proposal_test"
require_relative "v02_unit/cocobook_and_mcp_test"
