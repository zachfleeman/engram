#ifndef ENGRAM_CWEBKIT_SHIM_H
#define ENGRAM_CWEBKIT_SHIM_H

#include <webkit/webkit.h>
#include <jsc/jsc.h>
#include <gtk/gtk.h>

typedef void (*EngramWebMsgCallback)(const char *json_msg, void *user_data);

typedef struct {
    void *ctx;
    GDestroyNotify destroy;
    EngramWebMsgCallback cb;
} EngramWebBridge;

static inline void engram_web_bridge_free(gpointer data, GClosure *closure) {
    (void)closure;
    EngramWebBridge *b = (EngramWebBridge *)data;
    if (b) {
        if (b->destroy && b->ctx) {
            b->destroy(b->ctx);
        }
        g_free(b);
    }
}

static inline void engram_web_script_msg_trampoline(
    WebKitUserContentManager *manager,
    JSCValue *value,
    gpointer user_data
) {
    (void)manager;
    EngramWebBridge *b = (EngramWebBridge *)user_data;
    if (!b || !b->cb || !value) return;
    char *str = jsc_value_to_string(value);
    if (str) {
        b->cb(str, b->ctx);
        g_free(str);
    }
}

static inline gboolean engram_web_block_context_menu(
    WebKitWebView *web_view,
    WebKitContextMenu *context_menu,
    WebKitHitTestResult *hit_test_result,
    gpointer user_data
) {
    (void)web_view;
    (void)context_menu;
    (void)hit_test_result;
    (void)user_data;
    return FALSE; // Keep native copy/paste/spellcheck context menu inside editor
}

static inline GtkWidget *engram_webkit_view_new(void) {
    GtkWidget *wv = webkit_web_view_new();
    WebKitSettings *settings = webkit_web_view_get_settings(WEBKIT_WEB_VIEW(wv));
    if (settings) {
        webkit_settings_set_enable_smooth_scrolling(settings, TRUE);
        webkit_settings_set_enable_back_forward_navigation_gestures(settings, FALSE);
        webkit_settings_set_enable_javascript(settings, TRUE);
        webkit_settings_set_enable_developer_extras(settings, FALSE);
        webkit_settings_set_allow_file_access_from_file_urls(settings, FALSE);
        webkit_settings_set_allow_universal_access_from_file_urls(settings, FALSE);
    }
    return wv;
}

static inline void engram_webkit_set_bg_rgba(GtkWidget *wv, float r, float g, float b, float a) {
    GdkRGBA rgba = { r, g, b, a };
    webkit_web_view_set_background_color(WEBKIT_WEB_VIEW(wv), &rgba);
}

static inline void engram_webkit_register_bridge(
    GtkWidget *wv,
    const char *channel_name,
    EngramWebMsgCallback cb,
    void *ctx,
    GDestroyNotify destroy
) {
    WebKitUserContentManager *ucm = webkit_web_view_get_user_content_manager(WEBKIT_WEB_VIEW(wv));
    if (!ucm) return;

    char *signal_name = g_strdup_printf("script-message-received::%s", channel_name);
    EngramWebBridge *b = g_new0(EngramWebBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->cb = cb;

    g_signal_connect_data(
        ucm,
        signal_name,
        G_CALLBACK(engram_web_script_msg_trampoline),
        b,
        engram_web_bridge_free,
        0
    );
    g_free(signal_name);

    webkit_user_content_manager_register_script_message_handler(ucm, channel_name, NULL);
}

static inline void engram_webkit_load_html(GtkWidget *wv, const char *html) {
    webkit_web_view_load_html(WEBKIT_WEB_VIEW(wv), html, "engram://local/");
}

static inline void engram_webkit_eval_js(GtkWidget *wv, const char *script) {
    webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(wv), script, -1, NULL, NULL, NULL, NULL, NULL);
}

#endif
