/* Small JSON DOM for the window snapshot and content-rule lists. */
#ifndef SEEK_JSON_H
#define SEEK_JSON_H

enum {
    SEEK_J_NULL = 0,
    SEEK_J_BOOL = 1,
    SEEK_J_NUM = 2,
    SEEK_J_STR = 3,
    SEEK_J_ARR = 4,
    SEEK_J_OBJ = 5
};

typedef struct SeekJson {
    int kind;
    int b;
    long long n;
    char *s;
    char *key;
    struct SeekJson *child;
    struct SeekJson *next;
} SeekJson;

SeekJson *seek_json_parse(const char *text);
void seek_json_free(SeekJson *v);
const SeekJson *seek_json_get(const SeekJson *obj, const char *key);
const char *seek_json_str(const SeekJson *obj, const char *key, const char *fallback);
int seek_json_bool(const SeekJson *obj, const char *key, int fallback);
long long seek_json_num(const SeekJson *obj, const char *key, long long fallback);
int seek_json_len(const SeekJson *arr);
const SeekJson *seek_json_at(const SeekJson *arr, int index);

#endif
