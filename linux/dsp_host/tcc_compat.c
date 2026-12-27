/*
 * Copyright (C) 2026 qumolangmo
 *
 * This file is part of Wecho.
 *
 * Wecho is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * Wecho is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with Wecho.  If not, see <https://www.gnu.org/licenses/>.
 */

// ABI compatibility layer between the legacy tcc API used by the native
// submodule (single-argument tcc_relocate, tcc_set_include_path) and the
// x86_64 libtcc 0.9.27 archive linked into this host. ScriptEffect.cpp is
// compiled against native/tcc/libtcc.h, so its call sites reference these
// symbols; the linker resolves them via -Wl,--wrap=... and we forward to
// the real 0.9.27 entry points.

#include "libtcc.h"

#include <stdlib.h>
#include <string.h>

int __real_tcc_relocate(TCCState*, void*);
int __real_tcc_set_options(TCCState*, const char*);
void __real_tcc_delete(TCCState*);

/* Runtime memory handed to the 0.9.27 two-arg relocate; the legacy single-arg
 * API keeps it owned by the state, so track it and release in tcc_delete. */
#define MAX_TRACKED 8
static struct {
    TCCState* state;
    void* mem;
} g_runtime[MAX_TRACKED];

int __wrap_tcc_relocate(TCCState* s) {
    int size = __real_tcc_relocate(s, NULL);
    if (size <= 0) return size;
    void* mem = malloc((size_t)size);
    if (!mem) return -1;
    if (__real_tcc_relocate(s, mem) < 0) {
        free(mem);
        return -1;
    }
    int i;
    for (i = 0; i < MAX_TRACKED; i++) {
        if (g_runtime[i].state == NULL || g_runtime[i].state == s) {
            if (g_runtime[i].state != NULL) free(g_runtime[i].mem);
            g_runtime[i].state = s;
            g_runtime[i].mem = mem;
            return 0;
        }
    }
    free(mem);
    return 0;
}

void __wrap_tcc_delete(TCCState* s) {
    int i;
    for (i = 0; i < MAX_TRACKED; i++) {
        if (g_runtime[i].state == s) {
            free(g_runtime[i].mem);
            g_runtime[i].state = NULL;
            g_runtime[i].mem = NULL;
        }
    }
    __real_tcc_delete(s);
}

/* 0.9.27 dropped this symbol; appending is equivalent for our single-call
 * usage in ScriptEffect (search order gains the cache include dir). */
void tcc_set_include_path(TCCState* s, const char* path) {
    tcc_add_include_path(s, path);
}

/* 0.9.27 parses most options but rejects "-std=c99"; strip the -std= token
 * and forward the rest (the compiler already accepts C99 by default). */
int __wrap_tcc_set_options(TCCState* s, const char* opts) {
    char buf[512];
    int n = 0;
    const char* p = opts;
    while (*p && n < (int)sizeof(buf) - 1) {
        const char* end = p;
        while (*end && *end != ' ') end++;
        if (p != opts) buf[n++] = ' ';
        if (strncmp(p, "-std=", 5) != 0) {
            size_t len = (size_t)(end - p);
            if (n + (int)len >= (int)sizeof(buf)) break;
            memcpy(buf + n, p, len);
            n += (int)len;
        }
        p = (*end == ' ') ? end + 1 : end;
    }
    buf[n] = '\0';
    return __real_tcc_set_options(s, buf);
}
