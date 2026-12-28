#include "seek_shield.h"
#include "seek_json.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>

static char *dup_str(const char *s) {
    size_t n = strlen(s);
    char *out = (char *)malloc(n + 1);
    if (out) memcpy(out, s, n + 1);
    return out;
}

typedef struct SeekRule {
    char *domain;
    int third_party;
    int block;
} SeekRule;

static SeekRule g_rules[160];
static int g_rule_n = 0;
static int g_enabled = 1;
static char *g_css = NULL;

static void ascii_lower(char *s) {
    for (; s && *s; s++) {
        if (*s >= 'A' && *s <= 'Z') *s = (char)(*s - 'A' + 'a');
    }
}

static const char *host_of(const char *url, char *buf, size_t n) {
    buf[0] = 0;
    if (!url || n < 2) return buf;
    const char *p = strstr(url, "://");
    p = p ? p + 3 : url;
    size_t i = 0;
    if (*p == '[') {
        while (*p && *p != ']' && i + 1 < n) buf[i++] = (char)tolower((unsigned char)*p++);
        if (*p == ']' && i + 1 < n) buf[i++] = ']';
    } else {
        while (*p && *p != '/' && *p != ':' && *p != '?' && *p != '#' && *p != '\\' && i + 1 < n) {
            buf[i++] = (char)tolower((unsigned char)*p++);
        }
    }
    buf[i] = 0;
    return buf;
}

static int host_is(const char *host, const char *domain) {
    size_t hl = strlen(host), dl = strlen(domain);
    if (dl == 0 || hl < dl) return 0;
    if (strcmp(host + hl - dl, domain) != 0) return 0;
    return hl == dl || host[hl - dl - 1] == '.';
}

/* Pull `doubleclick.net` out of `^https?://([^/]+\.)?doubleclick\.net[:/]`. */
static char *domain_from_filter(const char *filter) {
    if (!filter) return NULL;
    const char *mark = strstr(filter, ".)?");
    const char *start = mark ? mark + 3 : NULL;
    if (!start) {
        const char *alt = strstr(filter, "://");
        start = alt ? alt + 3 : filter;
    }
    char tmp[256];
    size_t n = 0;
    for (const char *p = start; *p && n + 1 < sizeof(tmp); p++) {
        if (*p == '\\' && p[1]) {
            p++;
            if (*p == '.') tmp[n++] = '.';
            else tmp[n++] = *p;
            continue;
        }
        if (*p == '[' || *p == '/' || *p == '^' || *p == '$' || *p == ' ' ) break;
        if (*p == ':' && p[1] == '/') break;
        tmp[n++] = *p;
    }
    while (n && (tmp[n - 1] == '.' || tmp[n - 1] == '*')) n--;
    if (n == 0 || !strchr(tmp, '.')) return NULL;
    tmp[n] = 0;
    ascii_lower(tmp);
    return dup_str(tmp);
}

static void clear_rules(void) {
    for (int i = 0; i < g_rule_n; i++) free(g_rules[i].domain);
    g_rule_n = 0;
    free(g_css);
    g_css = NULL;
}

static void add_selector(const char *selector) {
    if (!selector || !selector[0]) return;
    size_t sl = strlen(selector);
    const char *tail = " { display: none !important; }\n";
    size_t tl = strlen(tail);
    size_t ol = g_css ? strlen(g_css) : 0;
    char *next = (char *)realloc(g_css, ol + sl + tl + 1);
    if (!next) return;
    memcpy(next + ol, selector, sl);
    memcpy(next + ol + sl, tail, tl + 1);
    g_css = next;
}

void seek_shield_set(const char *json, int enabled) {
    g_enabled = enabled ? 1 : 0;
    clear_rules();
    SeekJson *root = seek_json_parse(json ? json : "[]");
    if (!root || root->kind != SEEK_J_ARR) {
        seek_json_free(root);
        return;
    }
    for (const SeekJson *rule = root->child; rule && g_rule_n < 160; rule = rule->next) {
        const SeekJson *trigger = seek_json_get(rule, "trigger");
        const SeekJson *action = seek_json_get(rule, "action");
        const char *type = action ? seek_json_str(action, "type", "") : "";
        if (strcmp(type, "css-display-none") == 0) {
            add_selector(action ? seek_json_str(action, "selector", "") : "");
            continue;
        }
        if (strcmp(type, "block") != 0 || !trigger) continue;
        char *domain = domain_from_filter(seek_json_str(trigger, "url-filter", ""));
        if (!domain) continue;
        int third = 0;
        const SeekJson *load = seek_json_get(trigger, "load-type");
        if (load && load->kind == SEEK_J_ARR) {
            for (const SeekJson *item = load->child; item; item = item->next) {
                if (item->kind == SEEK_J_STR && item->s && strcmp(item->s, "third-party") == 0) third = 1;
            }
        }
        g_rules[g_rule_n].domain = domain;
        g_rules[g_rule_n].third_party = third;
        g_rules[g_rule_n].block = 1;
        g_rule_n++;
    }
    seek_json_free(root);
}

int seek_shield_enabled(void) { return g_enabled; }

int seek_shield_block(const char *request_url, const char *page_url) {
    if (!g_enabled || !request_url) return 0;
    char host[256], page[256];
    host_of(request_url, host, sizeof(host));
    host_of(page_url ? page_url : "", page, sizeof(page));
    if (!host[0]) return 0;
    for (int i = 0; i < g_rule_n; i++) {
        if (!g_rules[i].block || !host_is(host, g_rules[i].domain)) continue;
        if (g_rules[i].third_party && page[0] && host_is(page, g_rules[i].domain)) continue;
        return 1;
    }
    return 0;
}

const char *seek_shield_css(void) { return g_css ? g_css : ""; }
