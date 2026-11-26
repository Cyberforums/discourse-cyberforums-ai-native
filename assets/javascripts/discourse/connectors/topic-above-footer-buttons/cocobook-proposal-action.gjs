import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { on } from "@ember/modifier";
import { action } from "@ember/object";
import { service } from "@ember/service";
import icon from "discourse/ui-kit/helpers/d-icon";
import { ajax } from "discourse/lib/ajax";
import { extractError } from "discourse/lib/ajax-error";
import { i18n } from "discourse-i18n";

const EXCLUDED_CATEGORY_IDS = new Set([3, 23, 56, 64]);
const BLOCKED_TAGS = new Set(["ai-doc-synced", "ai-noindex"]);

function normalizeTagNames(rawTags) {
  if (!Array.isArray(rawTags)) {
    return [];
  }
  return rawTags
    .map((tag) => {
      if (typeof tag === "string") {
        return tag.trim().toLowerCase();
      }
      if (tag && typeof tag.name === "string") {
        return tag.name.trim().toLowerCase();
      }
      return "";
    })
    .filter(Boolean);
}

export default class CocobookProposalAction extends Component {
  @service currentUser;
  @service site;
  @service siteSettings;

  @tracked isOpen = false;
  @tracked isLoading = false;
  @tracked isSubmitting = false;
  @tracked errorMessage = null;
  @tracked eligible = false;
  @tracked ineligibleReason = null;
  @tracked patConfigured = false;
  @tracked title = "";
  @tracked targetBookSlug = "";
  @tracked markdown = "";
  @tracked redactions = { email: 0, phone: 0, ip: 0, secret: 0, total: 0 };
  @tracked proposalId = null;
  @tracked submitResult = null;
  @tracked copyState = null;

  get topic() {
    return this.args.outletArgs?.model || this.args.outletArgs?.topic || null;
  }

  get activeProposalId() {
    return this.proposalId || this.topic?.cocobook_proposal_id || null;
  }

  get shouldShow() {
    if (
      !this.siteSettings?.cyberforums_ai_native_enabled ||
      !this.siteSettings?.cyberforums_ai_native_cocobook_propose_enabled
    ) {
      return false;
    }

    if (!this.currentUser?.staff) {
      return false;
    }

    const topic = this.topic;
    if (!topic) {
      return false;
    }

    if (topic.archetype !== "regular" || topic.isPrivateMessage) {
      return false;
    }

    const categoryId = Number(topic.category_id);
    if (!Number.isInteger(categoryId) || categoryId <= 0) {
      return false;
    }
    if (EXCLUDED_CATEGORY_IDS.has(categoryId)) {
      return false;
    }

    const category =
      topic.category ||
      this.site?.categories?.find((cat) => Number(cat.id) === categoryId);
    if (!category || category.read_restricted) {
      return false;
    }

    const isSolved = Boolean(
      topic.accepted_answer || topic.has_accepted_answer
    );
    if (!isSolved) {
      return false;
    }

    const tagNames = normalizeTagNames(topic.tags);
    if (tagNames.some((tag) => BLOCKED_TAGS.has(tag))) {
      return false;
    }

    return true;
  }

  get actionButtonLabel() {
    if (this.activeProposalId) {
      return i18n("cyberforums_ai_native.doc_proposal.action_button_pushed", {
        proposal_id: this.activeProposalId,
      });
    }
    return i18n("cyberforums_ai_native.doc_proposal.action_button");
  }

  get redactionSummaryText() {
    const r = this.redactions || {};
    return i18n("cyberforums_ai_native.doc_proposal.redaction_summary", {
      total: r.total || 0,
      email: r.email || 0,
      phone: r.phone || 0,
      ip: r.ip || 0,
      secret: r.secret || 0,
    });
  }

  get copyButtonLabel() {
    if (this.copyState === "copied") {
      return i18n("cyberforums_ai_native.doc_proposal.copied_button");
    }
    return i18n("cyberforums_ai_native.doc_proposal.copy_button");
  }

  get copyFailed() {
    return this.copyState === "failed";
  }

  get submitButtonLabel() {
    if (this.isSubmitting) {
      return i18n("cyberforums_ai_native.doc_proposal.submitting_button");
    }
    return i18n("cyberforums_ai_native.doc_proposal.submit_button");
  }

  @action
  async openModal() {
    if (!this.topic) {
      return;
    }

    this.isOpen = true;
    this.isLoading = true;
    this.errorMessage = null;
    this.submitResult = null;
    this.copyState = null;

    try {
      const data = await ajax(
        `/cyberforums-ai-native/topics/${this.topic.id}/doc-proposal-preview.json`
      );
      this.eligible = Boolean(data.eligible);
      this.ineligibleReason = data.reason || null;
      this.patConfigured = Boolean(data.pat_configured);
      this.title = data.title || "";
      this.targetBookSlug = data.target_book_slug || "";
      this.markdown = data.markdown || "";
      this.redactions = data.redactions || {
        email: 0,
        phone: 0,
        ip: 0,
        secret: 0,
        total: 0,
      };
      if (data.proposal_id) {
        this.proposalId = data.proposal_id;
      }
    } catch (error) {
      this.errorMessage = extractError(error);
    } finally {
      this.isLoading = false;
    }
  }

  @action
  closeModal() {
    this.isOpen = false;
  }

  @action
  handleBackdropClick(event) {
    if (event.target === event.currentTarget) {
      this.closeModal();
    }
  }

  @action
  handleKeydown(event) {
    if (event.key === "Escape") {
      this.closeModal();
    }
  }

  @action
  updateTitle(event) {
    this.title = event.target.value;
  }

  @action
  updateBookSlug(event) {
    this.targetBookSlug = event.target.value;
  }

  @action
  updateMarkdown(event) {
    this.markdown = event.target.value;
  }

  @action
  async copyDraft() {
    this.copyState = null;
    try {
      if (navigator?.clipboard?.writeText) {
        await navigator.clipboard.writeText(this.markdown);
        this.copyState = "copied";
        return;
      }
    } catch {
      // Fallback below
    }

    try {
      const helper = document.createElement("textarea");
      helper.value = this.markdown;
      helper.setAttribute("readonly", "readonly");
      helper.className = "cf-ai-doc-sr-only";
      document.body.appendChild(helper);
      helper.select();
      const ok = document.execCommand("copy");
      document.body.removeChild(helper);
      this.copyState = ok ? "copied" : "failed";
    } catch {
      this.copyState = "failed";
    }
  }

  @action
  async submitProposal() {
    if (!this.topic || this.isSubmitting || !this.patConfigured) {
      return;
    }

    this.isSubmitting = true;
    this.errorMessage = null;
    this.submitResult = null;

    try {
      const res = await ajax(
        `/cyberforums-ai-native/topics/${this.topic.id}/doc-proposal.json`,
        {
          type: "POST",
          data: {
            title: this.title,
            target_book_slug: this.targetBookSlug,
            markdown: this.markdown,
          },
        }
      );

      this.submitResult = {
        proposalId: res.proposal_id || null,
        reviewUrl: res.review_url || null,
      };
      if (res.proposal_id) {
        this.proposalId = res.proposal_id;
      }
    } catch (error) {
      this.errorMessage = extractError(error);
    } finally {
      this.isSubmitting = false;
    }
  }

  <template>
    {{#if this.shouldShow}}
      <div class="cf-ai-doc-trigger-wrap">
        <button
          type="button"
          class="btn btn-default cf-ai-doc-trigger"
          {{on "click" this.openModal}}
        >
          {{icon "book"}}
          <span class="cf-ai-doc-trigger__label">
            {{this.actionButtonLabel}}
          </span>
        </button>
      </div>

      {{#if this.isOpen}}
        <div
          class="cf-ai-doc-overlay"
          role="dialog"
          aria-modal="true"
          aria-labelledby="cf-ai-doc-modal-title"
          {{on "click" this.handleBackdropClick}}
          {{on "keydown" this.handleKeydown}}
        >
          <div class="cf-ai-doc-panel">
            <header class="cf-ai-doc-header">
              <div class="cf-ai-doc-header__copy">
                <h3 id="cf-ai-doc-modal-title" class="cf-ai-doc-title">
                  {{i18n "cyberforums_ai_native.doc_proposal.modal_title"}}
                </h3>
                <p class="cf-ai-doc-subtitle">
                  {{i18n "cyberforums_ai_native.doc_proposal.modal_subtitle"}}
                </p>
              </div>
              <button
                type="button"
                class="btn btn-flat cf-ai-doc-close"
                aria-label={{i18n
                  "cyberforums_ai_native.doc_proposal.close_label"
                }}
                {{on "click" this.closeModal}}
              >
                {{icon "xmark"}}
              </button>
            </header>

            <div class="cf-ai-doc-body">
              {{#if this.isLoading}}
                <div class="cf-ai-doc-loading">
                  {{i18n "cyberforums_ai_native.doc_proposal.loading"}}
                </div>
              {{else if this.errorMessage}}
                <div class="cf-ai-doc-alert cf-ai-doc-alert--error">
                  {{this.errorMessage}}
                </div>
              {{/if}}

              {{#unless this.isLoading}}
                {{#if this.eligible}}
                  <div class="cf-ai-doc-redaction-bar">
                    {{this.redactionSummaryText}}
                  </div>

                  {{#unless this.patConfigured}}
                    <div class="cf-ai-doc-alert cf-ai-doc-alert--warn">
                      {{i18n
                        "cyberforums_ai_native.doc_proposal.pat_missing_notice"
                      }}
                    </div>
                  {{/unless}}

                  {{#if this.submitResult}}
                    <div class="cf-ai-doc-alert cf-ai-doc-alert--success">
                      <p class="cf-ai-doc-alert__line">
                        {{i18n
                          "cyberforums_ai_native.doc_proposal.submit_success"
                        }}
                      </p>
                      {{#if this.submitResult.proposalId}}
                        <p class="cf-ai-doc-alert__line">
                          {{i18n
                            "cyberforums_ai_native.doc_proposal.proposal_id_label"
                          }}:
                          <code class="cf-ai-doc-code">
                            {{this.submitResult.proposalId}}
                          </code>
                        </p>
                      {{/if}}
                      {{#if this.submitResult.reviewUrl}}
                        <p class="cf-ai-doc-alert__line">
                          <a
                            class="cf-ai-doc-review-link"
                            href={{this.submitResult.reviewUrl}}
                            target="_blank"
                            rel="noopener noreferrer"
                          >
                            {{i18n
                              "cyberforums_ai_native.doc_proposal.open_review_queue"
                            }}
                          </a>
                        </p>
                      {{/if}}
                    </div>
                  {{/if}}

                  <div class="cf-ai-doc-field">
                    <label
                      class="cf-ai-doc-label"
                      for="cf-ai-doc-title-input"
                    >
                      {{i18n "cyberforums_ai_native.doc_proposal.title_label"}}
                    </label>
                    <input
                      id="cf-ai-doc-title-input"
                      type="text"
                      class="cf-ai-doc-input"
                      value={{this.title}}
                      {{on "input" this.updateTitle}}
                    />
                  </div>

                  <div class="cf-ai-doc-field">
                    <label
                      class="cf-ai-doc-label"
                      for="cf-ai-doc-book-input"
                    >
                      {{i18n
                        "cyberforums_ai_native.doc_proposal.book_slug_label"
                      }}
                    </label>
                    <input
                      id="cf-ai-doc-book-input"
                      type="text"
                      class="cf-ai-doc-input"
                      value={{this.targetBookSlug}}
                      {{on "input" this.updateBookSlug}}
                    />
                    <span class="cf-ai-doc-hint">
                      {{i18n
                        "cyberforums_ai_native.doc_proposal.book_slug_hint"
                      }}
                    </span>
                  </div>

                  <div class="cf-ai-doc-field">
                    <label
                      class="cf-ai-doc-label"
                      for="cf-ai-doc-md-textarea"
                    >
                      {{i18n
                        "cyberforums_ai_native.doc_proposal.markdown_label"
                      }}
                    </label>
                    <textarea
                      id="cf-ai-doc-md-textarea"
                      class="cf-ai-doc-textarea"
                      rows="14"
                      value={{this.markdown}}
                      {{on "input" this.updateMarkdown}}
                    ></textarea>
                  </div>

                  {{#if this.copyFailed}}
                    <div class="cf-ai-doc-alert cf-ai-doc-alert--warn">
                      {{i18n "cyberforums_ai_native.doc_proposal.copy_failed"}}
                    </div>
                  {{/if}}
                {{else}}
                  {{#unless this.errorMessage}}
                    <div class="cf-ai-doc-alert cf-ai-doc-alert--warn">
                      {{i18n "cyberforums_ai_native.doc_proposal.not_eligible"}}
                      {{#if this.ineligibleReason}}
                        ({{this.ineligibleReason}})
                      {{/if}}
                    </div>
                  {{/unless}}
                {{/if}}
              {{/unless}}
            </div>

            <footer class="cf-ai-doc-footer">
              {{#if this.eligible}}
                {{#if this.patConfigured}}
                  <button
                    type="button"
                    class="btn btn-primary cf-ai-doc-submit"
                    disabled={{this.isSubmitting}}
                    {{on "click" this.submitProposal}}
                  >
                    {{this.submitButtonLabel}}
                  </button>
                  <button
                    type="button"
                    class="btn btn-default cf-ai-doc-copy"
                    {{on "click" this.copyDraft}}
                  >
                    {{this.copyButtonLabel}}
                  </button>
                {{else}}
                  <button
                    type="button"
                    class="btn btn-primary cf-ai-doc-copy"
                    {{on "click" this.copyDraft}}
                  >
                    {{this.copyButtonLabel}}
                  </button>
                {{/if}}
              {{/if}}
              <button
                type="button"
                class="btn btn-flat cf-ai-doc-cancel"
                {{on "click" this.closeModal}}
              >
                {{i18n "cyberforums_ai_native.doc_proposal.close_label"}}
              </button>
            </footer>
          </div>
        </div>
      {{/if}}
    {{/if}}
  </template>
}
