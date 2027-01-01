// SPDX-License-Identifier: LGPL-2.1-or-later
// Build into the disposable Wine 11.23 winemac.so for DXMT 0.81 only.
// The DXMT HWND thunk reads slot 3 of its window snapshot, then passes
// that opaque handle straight back to the view constructor. Wine 11.23
// instead creates the visible client view as part of a client_surface.
#include "config.h"
#include <stddef.h>
#include <pthread.h>
#include <stdlib.h>
#include "macdrv.h"

struct dxmt_window {
    HWND hwnd;
    WineWindow *window;
    WineContentView *view;
    struct client_surface *client;
};

struct dxmt_view {
    struct client_surface *client;
    WineMetalView *metal;
    CAMetalLayer *layer;
    struct dxmt_view *next;
};

// A GDI flush hides the previously presented client (surface.c). Restore
// only the surface attached to this layer, as Wine's Vulkan path does.
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct dxmt_view *views;

__attribute__((visibility("default")))
void xePresentLayer(CAMetalLayer *layer)
{
    struct client_surface *client = NULL;
    pthread_mutex_lock(&lock);
    for (struct dxmt_view *it = views; it; it = it->next) {
        if (it->layer != layer) continue;
        client = it->client;
        client_surface_add_ref(client);
        break;
    }
    pthread_mutex_unlock(&lock);
    if (client) {
        client_surface_present(client);
        client_surface_release(client);
    }
}

static struct dxmt_window empty_window;
static struct dxmt_window *acquire_window(HWND hwnd)
{
    if (!hwnd) return &empty_window;
    struct dxmt_window *snapshot = calloc(1, sizeof(*snapshot));
    struct macdrv_win_data *data;
    // DXMT always reads the snapshot, even for an invalid window.
    if (!snapshot) return &empty_window;
    snapshot->hwnd = hwnd;
    if ((data = get_win_data(hwnd))) {
        snapshot->window = data->cocoa_window;
        release_win_data(data);
        if (snapshot->window) snapshot->client = macdrv_CreateClientSurface(hwnd, 0, FALSE);
    }
    return snapshot;
}

static void release_window(struct dxmt_window *snapshot)
{
    if (snapshot->client) client_surface_release(snapshot->client);
    if (snapshot != &empty_window) free(snapshot);
}

static struct dxmt_view *create_view(struct client_surface *client, MTLDevice_id device)
{
    struct dxmt_view *handle;
    if (!client || !device || !(handle = malloc(sizeof(*handle)))) return NULL;
    handle->metal = macdrv_view_create_metal_view(impl_from_client_surface(client)->cocoa_view, device);
    if (!handle->metal) {
        free(handle);
        return NULL;
    }
    client_surface_add_ref(client);
    handle->client = client;
    handle->layer = macdrv_view_get_metal_layer(handle->metal);
    pthread_mutex_lock(&lock);
    handle->next = views;
    views = handle;
    pthread_mutex_unlock(&lock);
    return handle;
}

static CAMetalLayer *get_layer(struct dxmt_view *handle)
{
    return handle->layer;
}

static void release_view(struct dxmt_view *handle)
{
    if (!handle) return;
    pthread_mutex_lock(&lock);
    struct dxmt_view **it = &views;
    while (*it && *it != handle) it = &(*it)->next;
    if (*it) *it = handle->next;
    pthread_mutex_unlock(&lock);
    macdrv_view_release_metal_view(handle->metal);
    client_surface_release(handle->client);
    free(handle);
}

// Only these five callbacks are consumed by winemetal_unix.c in v0.81.
// The view handle is opaque through ID3D11SwapChain creation and teardown.
struct dxmt_table {
    void (*reserved0)(void);
    struct dxmt_window *(*get)(HWND);
    void (*release)(struct dxmt_window *);
    void (*reserved3[3])(void);
    struct dxmt_view *(*create)(struct client_surface *, MTLDevice_id);
    CAMetalLayer *(*layer)(struct dxmt_view *);
    void (*destroy)(struct dxmt_view *);
    void (*reserved9)(void);
};
_Static_assert(sizeof(void *) == 8 && offsetof(struct dxmt_window, client) == 24 &&
               offsetof(struct dxmt_table, create) == 48 && sizeof(struct dxmt_table) == 80,
               "DXMT 0.81 x86_64 layout");
__attribute__((visibility("default")))
const struct dxmt_table macdrv_functions = {
    .get = acquire_window, .release = release_window,
    .create = create_view, .layer = get_layer, .destroy = release_view
};
