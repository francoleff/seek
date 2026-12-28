#include "seek_json.h"

#include <ctype.h>
#include <stdlib.h>
#include <string.h>

static SeekJson *j_new(int kind) {
    SeekJson *v = (SeekJson *)calloc(1, sizeof(*v));
    if (v) v->kind = kind;
    return v;
}

static const char *skip(const char *p) {
    while (*p == ' ' || *p == '\t' || *p == '\n' || *p == '\r') p++;
    return p;
}

static int hex_nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static void utf8_push(char **buf, size_t *len, size_t *cap, unsigned cp) {
    char tmp[4];
    int n = 0;
    if (cp > 0x10FFFF || (cp >= 0xD800 && cp <= 0xDFFF)) cp = 0xFFFD;
    if (cp < 0x80) {
        tmp[0] = (char)cp;
        n = 1;
    } else if (cp < 0x800) {
        tmp[0] = (char)(0xC0 | (cp >> 6));
        tmp[1] = (char)(0x80 | (cp & 0x3F));
        n = 2;
    } else if (cp < 0x10000) {
        tmp[0] = (char)(0xE0 | (cp >> 12));
        tmp[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
        tmp[2] = (char)(0x80 | (cp & 0x3F));
        n = 3;
    } else {
        tmp[0] = (char)(0xF0 | (cp >> 18));
        tmp[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
        tmp[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
        tmp[3] = (char)(0x80 | (cp & 0x3F));
        n = 4;
    }
    if (*len + (size_t)n + 1 > *cap) {
        size_t nc = *cap ? *cap * 2 : 32;
        while (nc < *len + (size_t)n + 1) nc *= 2;
        char *nb = (char *)realloc(*buf, nc);
        if (!nb) return;
        *buf = nb;
        *cap = nc;
    }
    memcpy(*buf + *len, tmp, (size_t)n);
    *len += (size_t)n;
    (*buf)[*len] = 0;
}

static const char *parse_string(const char *p, char **out) {
    char *buf = NULL;
    size_t len = 0, cap = 0;
    if (*p != '"') return NULL;
    p++;
    while (*p && *p != '"') {
        unsigned char c = (unsigned char)*p++;
        if (c == '\\') {
            char e = *p++;
            if (e == 'u') {
                int h0 = hex_nibble(p[0]), h1 = hex_nibble(p[1]), h2 = hex_nibble(p[2]), h3 = hex_nibble(p[3]);
                if (h0 < 0 || h1 < 0 || h2 < 0 || h3 < 0) {
                    free(buf);
                    return NULL;
                }
                unsigned cp = (unsigned)((h0 << 12) | (h1 << 8) | (h2 << 4) | h3);
                p += 4;
                if (cp >= 0xD800 && cp <= 0xDBFF && p[0] == '\\' && p[1] == 'u') {
                    int g0 = hex_nibble(p[2]), g1 = hex_nibble(p[3]), g2 = hex_nibble(p[4]), g3 = hex_nibble(p[5]);
                    if (g0 >= 0 && g1 >= 0 && g2 >= 0 && g3 >= 0) {
                        unsigned lo = (unsigned)((g0 << 12) | (g1 << 8) | (g2 << 4) | g3);
                        if (lo >= 0xDC00 && lo <= 0xDFFF) {
                            cp = 0x10000 + (((cp - 0xD800) << 10) | (lo - 0xDC00));
                            p += 6;
                        }
                    }
                }
                utf8_push(&buf, &len, &cap, cp);
            } else if (e == '"' || e == '\\' || e == '/') {
                utf8_push(&buf, &len, &cap, (unsigned char)e);
            } else if (e == 'b') utf8_push(&buf, &len, &cap, '\b');
            else if (e == 'f') utf8_push(&buf, &len, &cap, '\f');
            else if (e == 'n') utf8_push(&buf, &len, &cap, '\n');
            else if (e == 'r') utf8_push(&buf, &len, &cap, '\r');
            else if (e == 't') utf8_push(&buf, &len, &cap, '\t');
            else {
                free(buf);
                return NULL;
            }
        } else {
            utf8_push(&buf, &len, &cap, c);
        }
    }
    if (*p != '"') {
        free(buf);
        return NULL;
    }
    if (!buf) {
        buf = (char *)calloc(1, 1);
        if (!buf) return NULL;
    }
    *out = buf;
    return p + 1;
}

static const char *parse_value(const char *p, SeekJson **out);

static const char *parse_array(const char *p, SeekJson *arr) {
    SeekJson **link = &arr->child;
    p = skip(p);
    if (*p == ']') return p + 1;
    while (*p) {
        SeekJson *item = NULL;
        p = parse_value(p, &item);
        if (!p || !item) return NULL;
        *link = item;
        link = &item->next;
        p = skip(p);
        if (*p == ',') {
            p++;
            continue;
        }
        if (*p == ']') return p + 1;
        return NULL;
    }
    return NULL;
}

static const char *parse_object(const char *p, SeekJson *obj) {
    SeekJson **link = &obj->child;
    p = skip(p);
    if (*p == '}') return p + 1;
    while (*p) {
        char *key = NULL;
        p = skip(p);
        p = parse_string(p, &key);
        if (!p) return NULL;
        p = skip(p);
        if (*p != ':') {
            free(key);
            return NULL;
        }
        SeekJson *item = NULL;
        p = parse_value(p + 1, &item);
        if (!p || !item) {
            free(key);
            return NULL;
        }
        item->key = key;
        *link = item;
        link = &item->next;
        p = skip(p);
        if (*p == ',') {
            p++;
            continue;
        }
        if (*p == '}') return p + 1;
        return NULL;
    }
    return NULL;
}

static const char *parse_value(const char *p, SeekJson **out) {
    p = skip(p);
    if (*p == '"') {
        char *s = NULL;
        p = parse_string(p, &s);
        if (!p) return NULL;
        SeekJson *v = j_new(SEEK_J_STR);
        if (!v) {
            free(s);
            return NULL;
        }
        v->s = s;
        *out = v;
        return p;
    }
    if (*p == '{') {
        SeekJson *v = j_new(SEEK_J_OBJ);
        if (!v) return NULL;
        p = parse_object(p + 1, v);
        if (!p) {
            seek_json_free(v);
            return NULL;
        }
        *out = v;
        return p;
    }
    if (*p == '[') {
        SeekJson *v = j_new(SEEK_J_ARR);
        if (!v) return NULL;
        p = parse_array(p + 1, v);
        if (!p) {
            seek_json_free(v);
            return NULL;
        }
        *out = v;
        return p;
    }
    if (strncmp(p, "true", 4) == 0) {
        SeekJson *v = j_new(SEEK_J_BOOL);
        if (!v) return NULL;
        v->b = 1;
        *out = v;
        return p + 4;
    }
    if (strncmp(p, "false", 5) == 0) {
        SeekJson *v = j_new(SEEK_J_BOOL);
        if (!v) return NULL;
        *out = v;
        return p + 5;
    }
    if (strncmp(p, "null", 4) == 0) {
        SeekJson *v = j_new(SEEK_J_NULL);
        if (!v) return NULL;
        *out = v;
        return p + 4;
    }
    if (*p == '-' || isdigit((unsigned char)*p)) {
        char *end = NULL;
        long long n = strtoll(p, &end, 10);
        if (end == p) return NULL;
        SeekJson *v = j_new(SEEK_J_NUM);
        if (!v) return NULL;
        v->n = n;
        *out = v;
        if (*end == '.' || *end == 'e' || *end == 'E') {
            strtod(p, &end);
        }
        return end;
    }
    return NULL;
}

SeekJson *seek_json_parse(const char *text) {
    if (!text) return NULL;
    SeekJson *v = NULL;
    const char *p = parse_value(text, &v);
    if (!p || !v) return NULL;
    p = skip(p);
    if (*p != 0) {
        seek_json_free(v);
        return NULL;
    }
    return v;
}

void seek_json_free(SeekJson *v) {
    while (v) {
        SeekJson *next = v->next;
        seek_json_free(v->child);
        free(v->s);
        free(v->key);
        free(v);
        v = next;
    }
}

const SeekJson *seek_json_get(const SeekJson *obj, const char *key) {
    if (!obj || obj->kind != SEEK_J_OBJ || !key) return NULL;
    for (const SeekJson *c = obj->child; c; c = c->next) {
        if (c->key && strcmp(c->key, key) == 0) return c;
    }
    return NULL;
}

const char *seek_json_str(const SeekJson *obj, const char *key, const char *fallback) {
    const SeekJson *v = seek_json_get(obj, key);
    if (!v || v->kind != SEEK_J_STR || !v->s) return fallback;
    return v->s;
}

int seek_json_bool(const SeekJson *obj, const char *key, int fallback) {
    const SeekJson *v = seek_json_get(obj, key);
    if (!v || v->kind != SEEK_J_BOOL) return fallback;
    return v->b;
}

long long seek_json_num(const SeekJson *obj, const char *key, long long fallback) {
    const SeekJson *v = seek_json_get(obj, key);
    if (!v || v->kind != SEEK_J_NUM) return fallback;
    return v->n;
}

int seek_json_len(const SeekJson *arr) {
    if (!arr || (arr->kind != SEEK_J_ARR && arr->kind != SEEK_J_OBJ)) return 0;
    int n = 0;
    for (const SeekJson *c = arr->child; c; c = c->next) n++;
    return n;
}

const SeekJson *seek_json_at(const SeekJson *arr, int index) {
    if (!arr || index < 0) return NULL;
    const SeekJson *c = arr->child;
    while (c && index--) c = c->next;
    return c;
}
