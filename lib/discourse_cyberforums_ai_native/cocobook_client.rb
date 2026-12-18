# frozen_string_literal: true

require "json"
require "net/http"
require "uri"

module DiscourseCyberforumsAiNative
  module CocobookClient
    class Error < StandardError; end
    class ConfigError < Error; end
    class RequestError < Error; end

    DEFAULT_TIMEOUT_SECONDS = 15
    DEFAULT_AGENT_NAME = "cyberforums-ai-native"
    DEFAULT_WORKSPACE = "ops"

    module_function

    def configured_endpoint
      SiteSetting.cyberforums_ai_native_cocobook_endpoint.to_s.strip
    end

    def configured_pat
      SiteSetting.cyberforums_ai_native_cocobook_pat.to_s.strip
    end

    def validate_endpoint!(url, allowed_endpoint: configured_endpoint)
      raw = url.to_s.strip
      raise ConfigError, "CocoBook endpoint URL is blank" if raw.empty?

      uri =
        begin
          URI.parse(raw)
        rescue URI::InvalidURIError
          raise ConfigError, "CocoBook endpoint URL is invalid"
        end

      unless uri.is_a?(URI::HTTPS) && uri.scheme == "https" && !uri.host.to_s.strip.empty?
        raise ConfigError, "CocoBook endpoint must use https://"
      end

      expected_raw = allowed_endpoint.to_s.strip
      if expected_raw.empty?
        raise ConfigError, "Configured CocoBook endpoint URL is blank"
      end

      expected_uri =
        begin
          URI.parse(expected_raw)
        rescue URI::InvalidURIError
          raise ConfigError, "Configured CocoBook endpoint URL is invalid"
        end

      unless expected_uri.is_a?(URI::HTTPS) && expected_uri.host.to_s.downcase == uri.host.to_s.downcase
        raise ConfigError, "Target host does not match configured CocoBook endpoint host"
      end

      uri
    end

    def build_rpc_payload(
      proposed_html:,
      proposed_name:,
      proposed_summary:,
      target_book_slug: nil,
      book_id: nil,
      page_id: nil,
      task_id: nil,
      source_url: nil,
      agent_name: DEFAULT_AGENT_NAME,
      workspace: DEFAULT_WORKSPACE,
      action: nil,
      auto_apply: false,
      request_id: 1
    )
      if auto_apply
        raise ArgumentError, "auto_apply=true is strictly forbidden; proposals must enter human Diff review"
      end

      resolved_action =
        action || ((task_id || page_id) ? "update_page_html" : "create_page")

      args = {
        "proposed_html" => proposed_html.to_s,
        "proposed_name" => proposed_name.to_s[0, 255],
        "proposed_summary" => proposed_summary.to_s[0, 1000],
        "agent_name" => agent_name.to_s[0, 60],
        "workspace" => workspace.to_s,
        "action" => resolved_action,
        "auto_apply" => false,
      }

      slug = target_book_slug.to_s.strip
      args["book_slug"] = slug unless slug.empty?
      args["book_id"] = book_id.to_i if !book_id.nil? && book_id.to_i > 0
      args["page_id"] = page_id.to_i if !page_id.nil? && page_id.to_i > 0
      args["task_id"] = task_id.to_i if !task_id.nil? && task_id.to_i > 0
      args["source_url"] = source_url.to_s.strip unless source_url.to_s.strip.empty?

      {
        "jsonrpc" => "2.0",
        "id" => request_id,
        "method" => "tools/call",
        "params" => {
          "name" => "docs_agent_submit_proposal",
          "arguments" => args,
        },
      }
    end

    def submit_proposal(
      proposed_html:,
      proposed_name:,
      proposed_summary:,
      target_book_slug: nil,
      book_id: nil,
      page_id: nil,
      task_id: nil,
      source_url: nil,
      endpoint: configured_endpoint,
      pat: configured_pat,
      auto_apply: false,
      timeout: DEFAULT_TIMEOUT_SECONDS,
      http_executor: nil
    )
      if auto_apply
        raise ArgumentError, "auto_apply=true is strictly forbidden; proposals must enter human Diff review"
      end

      cleaned_pat = pat.to_s.strip
      raise ConfigError, "CocoBook PAT is not configured" if cleaned_pat.empty?

      uri = validate_endpoint!(endpoint, allowed_endpoint: configured_endpoint)

      payload =
        build_rpc_payload(
          proposed_html: proposed_html,
          proposed_name: proposed_name,
          proposed_summary: proposed_summary,
          target_book_slug: target_book_slug,
          book_id: book_id,
          page_id: page_id,
          task_id: task_id,
          source_url: source_url,
          auto_apply: false,
        )

      body_json = JSON.generate(payload)
      headers = {
        "Authorization" => "Bearer #{cleaned_pat}",
        "Content-Type" => "application/json; charset=utf-8",
        "Accept" => "application/json",
        "User-Agent" => "discourse-cyberforums-ai-native/0.2.0",
      }

      status_code, response_body =
        if http_executor
          http_executor.call(uri, headers, body_json, timeout)
        else
          perform_https_post(uri, headers, body_json, timeout)
        end

      if status_code.to_i < 200 || status_code.to_i >= 300
        safe_err = Redactor.redact(response_body.to_s[0, 300])[:text]
        raise RequestError, "CocoBook MCP HTTP #{status_code}: #{safe_err}"
      end

      parse_rpc_response(response_body)
    end

    def parse_rpc_response(raw_body)
      parsed =
        begin
          JSON.parse(raw_body.to_s)
        rescue JSON::ParserError
          raise RequestError, "CocoBook MCP returned non-JSON response"
        end

      if parsed["error"]
        err_obj = parsed["error"].is_a?(Hash) ? parsed["error"] : { "message" => parsed["error"].to_s }
        msg = Redactor.redact(err_obj["message"].to_s)[:text]
        raise RequestError, "CocoBook MCP RPC error (#{err_obj['code']}): #{msg}"
      end

      result = parsed["result"].is_a?(Hash) ? parsed["result"] : {}
      data = extract_result_data(result)

      if result["isError"]
        err_msg = Redactor.redact((data["error"] || data["raw_text"] || "tool error").to_s)[:text]
        raise RequestError, "CocoBook MCP tool error: #{err_msg}"
      end

      docs_base = SiteSetting.cyberforums_ai_native_cocobook_docs_base_url.to_s.chomp("/")
      docs_base = "https://docs.cocobook.com" if docs_base.empty?
      proposal_id = (data["proposal_id"] || data["id"] || data["task_id"]).to_s.strip
      review_url = data["review_url"].to_s.strip
      review_url = "#{docs_base}/cocobook/agent" if review_url.empty?

      {
        ok: true,
        proposal_id: proposal_id.empty? ? nil : proposal_id,
        review_url: review_url,
        raw: data,
      }
    end

    def extract_result_data(result)
      if result["structuredContent"].is_a?(Hash)
        return result["structuredContent"]
      end

      content = result["content"]
      first = content.is_a?(Array) ? content.first : nil
      text = first.is_a?(Hash) ? first["text"].to_s : ""
      return {} if text.strip.empty?

      parsed = JSON.parse(text)
      parsed.is_a?(Hash) ? parsed : { "data" => parsed }
    rescue JSON::ParserError
      { "raw_text" => text }
    end
    private_class_method :extract_result_data

    def perform_https_post(uri, headers, body_json, timeout)
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = true
      http.open_timeout = timeout
      http.read_timeout = timeout

      request = Net::HTTP::Post.new(uri.request_uri, headers)
      request.body = body_json
      response = http.request(request)
      [response.code.to_i, response.body.to_s]
    rescue StandardError => e
      safe_msg = Redactor.redact(e.message.to_s)[:text]
      raise RequestError, "CocoBook MCP network error: #{safe_msg}"
    end
    private_class_method :perform_https_post
  end
end
