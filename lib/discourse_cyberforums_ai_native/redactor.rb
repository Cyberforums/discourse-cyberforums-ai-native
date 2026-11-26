# frozen_string_literal: true

module DiscourseCyberforumsAiNative
  module Redactor
    SECRET_PATTERNS = [
      [/\bcb_pat_[A-Za-z0-9_-]{4,160}\b/, "[redacted-secret]"],
      [/\bsk-[A-Za-z0-9_-]{12,}\b/, "[redacted-secret]"],
      [/\bgh[pousr]_[A-Za-z0-9]{20,}\b/, "[redacted-secret]"],
      [/\bg2a_[A-Za-z0-9_-]{8,}\b/, "[redacted-secret]"],
      [/\bBearer\s+(?!\[redacted-secret\])[A-Za-z0-9._~+\/=-]{8,}/i, "Bearer [redacted-secret]"],
      [
        /\b(api[_-]?key|access[_-]?token|auth[_-]?token|secret[_-]?key|secret|password|passwd|token)\s*[:=]\s*['"]?(?!\[redacted-secret\])[^\s'",;`\]]{6,}['"]?/i,
        "\\1=[redacted-secret]",
      ],
    ].freeze

    EMAIL_REGEX = /\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b/
    PHONE_REGEX = /(?<!\d)(?:\+?86[- ]?)?1[3-9]\d{9}(?!\d)/
    IPV4_REGEX =
      /(?<![.\w])(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)(?![.\w])/

    module_function

    def redact(text)
      cleaned = text.to_s.dup
      counts = { email: 0, phone: 0, ip: 0, secret: 0 }

      if cleaned.empty?
        return { text: "", redactions: counts, total_redactions: 0 }
      end

      SECRET_PATTERNS.each do |pattern, replacement|
        cleaned =
          cleaned.gsub(pattern) do |match|
            counts[:secret] += 1
            if replacement.include?("\\1")
              key_name = Regexp.last_match(1)
              "#{key_name}=[redacted-secret]"
            else
              replacement
            end
          end
      end

      cleaned =
        cleaned.gsub(EMAIL_REGEX) do
          counts[:email] += 1
          "[redacted-email]"
        end

      cleaned =
        cleaned.gsub(PHONE_REGEX) do
          counts[:phone] += 1
          "[redacted-phone]"
        end

      cleaned =
        cleaned.gsub(IPV4_REGEX) do
          counts[:ip] += 1
          "[redacted-ip]"
        end

      {
        text: cleaned,
        redactions: counts,
        total_redactions: counts.values.sum,
      }
    end

    def merge_counts(*redaction_hashes)
      merged = { email: 0, phone: 0, ip: 0, secret: 0 }
      redaction_hashes.compact.each do |hash|
        merged[:email] += (hash[:email] || hash["email"]).to_i
        merged[:phone] += (hash[:phone] || hash["phone"]).to_i
        merged[:ip] += (hash[:ip] || hash["ip"]).to_i
        merged[:secret] += (hash[:secret] || hash["secret"]).to_i
      end
      merged
    end
  end
end
