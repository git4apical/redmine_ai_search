# frozen_string_literal: true

get "ai_search", to: "ai_search#index", as: "ai_search"
post "ai_search/ask", to: "ai_search#ask", as: "ai_search_ask"
post "ai_search/test", to: "ai_search#test", as: "ai_search_test"
get "ai_search/rebuild_vectors", to: "ai_search#rebuild_vectors_status", as: "ai_search_rebuild_vectors_status"
post "ai_search/rebuild_vectors", to: "ai_search#rebuild_vectors", as: "ai_search_rebuild_vectors"
get "projects/:id/ai_search", to: "ai_search#index", as: "project_ai_search"
post "projects/:id/ai_search/ask", to: "ai_search#ask", as: "project_ai_search_ask"
