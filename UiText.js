// Shared tooltips and notification headlines may use rich-text auto-detection
// on older shells. Preserve all other characters without introducing entities
// that would show verbatim on a shell that already uses plain text.
function sharedText(value) {
    return String(value).replace(/</g, "\u2039").replace(/>/g, "\u203a")
}
