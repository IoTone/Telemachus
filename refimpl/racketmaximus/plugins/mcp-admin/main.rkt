#lang racket/base

;; plugins/mcp-admin/main.rkt — the operator's screen for MCP servers (#358).
;;
;; THE PLUGIN IS THE SCREEN AND NOTHING ELSE. Everything it does is a core route
;; under /api/mcp, which checks `instance:manage`, seals the token and writes the
;; audit entry (server/api/mcp.rkt). A route here would be a second place for each of
;; those rules, so there is none, and no tool either.
;;
;; The page is bundle/, opened from the plugin list on the console's Usage tab.
;; Everything a server sends (tool names, descriptions, errors) is somebody else's
;; text and is only ever set as text, never as markup.

(provide tools)
(define tools '())
