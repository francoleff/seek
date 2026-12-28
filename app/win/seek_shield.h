/* WebKit content-rule JSON, applied through WebView2 WebResourceRequested. */
#ifndef SEEK_SHIELD_H
#define SEEK_SHIELD_H

void seek_shield_set(const char *json, int enabled);
int seek_shield_enabled(void);
/* True when the request should be blocked. page_url may be empty. */
int seek_shield_block(const char *request_url, const char *page_url);
/* Extra CSS for css-display-none rules. Empty string when there is none. */
const char *seek_shield_css(void);

#endif
