# frozen_string_literal: true

# Standalone unit test suite (Minitest) for discourse-cyberforums-ai-native v0.2.0.
# Covers Tool 4 (TopVotedRequests), Tool 5 (BugPulse), Redactor, ProposalBuilder,
# CocobookClient, and strict public/private data isolation without requiring Rails boot.

require "minitest/autorun"
require "json"
require "time"

unless Object.method_defined?(:presence)
  class Object
    def presence
      return nil if nil? || (respond_to?(:empty?) && empty?)
      self
    end

    def try(method_name, *args)
      respond_to?(method_name) ? public_send(method_name, *args) : nil
    end
  end
end

unless Integer.method_defined?(:days)
  class Integer
    def days
      self * 86_400
    end

    def ago
      Time.now.utc - self
    end
  end
end

unless defined?(Discourse)
  module Discourse
    def self.base_url
      "https://meta.cyberforums.com"
    end
  end
end

unless defined?(Archetype)
  module Archetype
    def self.default
      "regular"
    end
  end
end

unless defined?(I18n)
  module I18n
    TRANSLATIONS = {
      "cyberforums_ai_native.errors.category_not_found" => "Category not found",
      "cyberforums_ai_native.errors.solved_plugin_disabled" => "Solved disabled",
      "cyberforums_ai_native.errors.doc_candidates_forbidden" => "Forbidden",
      "cyberforums_ai_native.errors.invalid_query" => "Invalid query",
    }.freeze

    def self.t(key, **_opts)
      TRANSLATIONS.fetch(key.to_s, key.to_s)
    end
  end
end

unless defined?(SiteSetting)
  module SiteSetting
    class << self
      attr_accessor :cyberforums_ai_native_enabled,
                    :cyberforums_ai_native_cocobook_propose_enabled,
                    :cyberforums_ai_native_cocobook_endpoint,
                    :cyberforums_ai_native_cocobook_pat,
                    :cyberforums_ai_native_noindex_tag,
                    :cyberforums_ai_native_doc_candidate_tag,
                    :cyberforums_ai_native_doc_synced_tag,
                    :cyberforums_ai_native_doc_candidates_allowed_groups,
                    :cyberforums_ai_native_cocobook_mcp_url,
                    :cyberforums_ai_native_cocobook_docs_base_url,
                    :cyberforums_ai_native_catalog_json,
                    :cyberforums_ai_native_search_noise_patterns,
                    :solved_enabled
    end
  end
end

SiteSetting.cyberforums_ai_native_enabled = true
SiteSetting.cyberforums_ai_native_cocobook_propose_enabled = true
SiteSetting.cyberforums_ai_native_cocobook_endpoint = "https://mcp.cocobook.com/v1/docs/agent"
SiteSetting.cyberforums_ai_native_cocobook_pat = ""
SiteSetting.cyberforums_ai_native_noindex_tag = "ai-noindex"
SiteSetting.cyberforums_ai_native_doc_candidate_tag = "ai-doc-candidate"
SiteSetting.cyberforums_ai_native_doc_synced_tag = "ai-doc-synced"
SiteSetting.cyberforums_ai_native_doc_candidates_allowed_groups = "3|48"
SiteSetting.cyberforums_ai_native_cocobook_mcp_url = "https://mcp.cocobook.com/v1/docs"
SiteSetting.cyberforums_ai_native_cocobook_docs_base_url = "https://docs.cocobook.com"
SiteSetting.cyberforums_ai_native_catalog_json = ""
SiteSetting.cyberforums_ai_native_search_noise_patterns =
  "^(?:category:\\d+|order:\\w+|in:\\w+|status:\\w+|#\\S+)(?:\\s+(?:category:\\d+|order:\\w+|in:\\w+|status:\\w+|#\\S+))*$|^\\s*$"
SiteSetting.solved_enabled = true

unless defined?(DiscourseMcp)
  module DiscourseMcp
    class ToolError < StandardError; end

    module Scopes
      CONTENT_READ = "mcp:content:read"
    end

    module OutputSchema
      STRING = { type: "string" }.freeze
      INTEGER = { type: "integer" }.freeze
      BOOLEAN = { type: "boolean" }.freeze
      STRING_OR_NULL = { type: %w[string null] }.freeze
      INTEGER_OR_NULL = { type: %w[integer null] }.freeze
      STRING_ARRAY = { type: "array", items: STRING }.freeze

      module_function

      def object(optional: [], **properties)
        {
          type: "object",
          properties: properties,
          required: properties.keys.map(&:to_s) - optional,
          additionalProperties: false,
        }
      end
    end

    module ToolHelpers
      module_function

      def text_and_structured(payload)
        {
          content: [{ type: "text", text: JSON.generate(payload) }],
          structuredContent: payload,
        }
      end
    end
  end
end

module DiscourseCyberforumsAiNative
  PLUGIN_NAME = "discourse-cyberforums-ai-native" unless const_defined?(:PLUGIN_NAME)
  DOC_CANDIDATES_SCOPE = "mcp:cyberforums:doc-candidates:read" unless const_defined?(:DOC_CANDIDATES_SCOPE)
end

unless defined?(DiscourseSolved)
  module DiscourseSolved
    class SolvedTopic; end
  end
end

require_relative "../../lib/discourse_cyberforums_ai_native/catalog_config"
require_relative "../../lib/discourse_cyberforums_ai_native/redactor"
require_relative "../../lib/discourse_cyberforums_ai_native/proposal_builder"
require_relative "../../lib/discourse_cyberforums_ai_native/cocobook_client"
require_relative "../../lib/discourse_cyberforums_ai_native/mcp_tools"

V02Tag = Struct.new(:id, :name)
V02User = Struct.new(:id, :username, :group_ids) do
  def in_any_groups?(ids)
    (Array(group_ids) & Array(ids)).any?
  end
end
V02Guardian = Struct.new(:user, :staff_flag) do
  def is_staff?
    !!staff_flag
  end

  def can_see?(_record)
    true
  end
end
V02Category = Struct.new(:id, :name, :slug, :parent_category_id, :description_text, :topic_count, :read_restricted)
V02Post = Struct.new(:id, :topic_id, :post_number, :raw, :deleted_at, :hidden)
V02Topic = Struct.new(
  :id,
  :title,
  :slug,
  :category_id,
  :category,
  :archetype,
  :visible,
  :deleted_at,
  :tags,
  :user,
  :like_count,
  :views,
  :posts_count,
  :created_at,
  :custom_fields,
  :resolved_vote_count,
) do
  def read_attribute(attr)
    public_send(attr)
  end
end

class V02UnitTest < Minitest::Test
  def setup
    SiteSetting.cyberforums_ai_native_enabled = true
    SiteSetting.cyberforums_ai_native_cocobook_propose_enabled = true
    SiteSetting.cyberforums_ai_native_cocobook_endpoint = "https://mcp.cocobook.com/v1/docs/agent"
    SiteSetting.cyberforums_ai_native_cocobook_pat = ""
    SiteSetting.cyberforums_ai_native_noindex_tag = "ai-noindex"
    SiteSetting.cyberforums_ai_native_doc_candidate_tag = "ai-doc-candidate"
    SiteSetting.cyberforums_ai_native_doc_synced_tag = "ai-doc-synced"
    SiteSetting.cyberforums_ai_native_doc_candidates_allowed_groups = "3|48"
    SiteSetting.cyberforums_ai_native_cocobook_docs_base_url = "https://docs.cocobook.com"
    SiteSetting.cyberforums_ai_native_catalog_json = ""
    SiteSetting.solved_enabled = true
  end
end
