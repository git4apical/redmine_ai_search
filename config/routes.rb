# frozen_string_literal: true

get "ai_search", to: "ai_search#index"
post "ai_search/ask", to: "ai_search#ask"
