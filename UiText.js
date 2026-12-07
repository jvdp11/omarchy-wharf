// Shared tooltips, menus, buttons, and notification headlines/bodies may pass
// through Omarchy components whose Text.textFormat the plugin does not own.
// Strip control and bidi-override characters and neutralize markup characters
// without introducing entities that would show verbatim in plain text.
function cleanText(value, multiline) {
    var s = String(value == null ? "" : value)
    if (multiline) {
        return s.replace(/[\u0000-\u0008\u000b-\u001f\u007f-\u009f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/g, "")
    }
    return s.replace(/[\u0000-\u001f\u007f-\u009f\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/g, " ")
}

function sharedText(value, multiline) {
    return cleanText(value, multiline)
        .replace(/</g, "\u2039")
        .replace(/>/g, "\u203a")
        .replace(/&/g, "\uff06")
}

// omarchy-notification-send parses options before its headline positional.
function notificationHeadline(value, limit) {
    var s = sharedText(value, false).trim()
    if (!s) s = "Wharf"
    if (s.charAt(0) === "-") s = "Wharf \u00b7 " + s
    return limit > 0 ? s.slice(0, limit) : s
}
