# frozen_string_literal: true

DiscourseCyberforumsAiNative::Engine.routes.draw do
  get "/topics/:topic_id/doc-proposal-preview" => "doc_proposals#preview",
      :defaults => { format: :json }
  post "/topics/:topic_id/doc-proposal" => "doc_proposals#create",
       :defaults => { format: :json }
end

Discourse::Application.routes.draw do
  mount ::DiscourseCyberforumsAiNative::Engine, at: "/cyberforums-ai-native"
end
