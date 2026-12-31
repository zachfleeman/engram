#ifndef ENGRAM_CWEBKIT_SHIM_H
#define ENGRAM_CWEBKIT_SHIM_H

#include <webkit/webkit.h>
#include <jsc/jsc.h>
#include <gtk/gtk.h>
#include <string.h>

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

static inline gboolean engram_webkit_editor_nav_policy(
    WebKitWebView *web_view,
    WebKitPolicyDecision *decision,
    WebKitPolicyDecisionType decision_type,
    gpointer user_data
) {
    (void)web_view;
    (void)user_data;
    if (decision_type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
        webkit_policy_decision_ignore(decision);
        return TRUE;
    }
    if (decision_type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) {
        WebKitNavigationAction *action = webkit_navigation_policy_decision_get_navigation_action(
            WEBKIT_NAVIGATION_POLICY_DECISION(decision)
        );
        if (action) {
            WebKitURIRequest *req = webkit_navigation_action_get_request(action);
            const char *uri = req ? webkit_uri_request_get_uri(req) : NULL;
            if (uri && (strncmp(uri, "engram://local/", 15) == 0 || strcmp(uri, "about:blank") == 0)) {
                return FALSE;
            }
        }
        webkit_policy_decision_ignore(decision);
        return TRUE;
    }
    return FALSE;
}

static inline GtkWidget *engram_webkit_view_new(void) {
    // Ephemeral network session keeps the local Markdown editor completely isolated
    // from persistent cookies/cache and from any external authentication sessions.
    WebKitNetworkSession *session = webkit_network_session_new_ephemeral();
    webkit_network_session_set_persistent_credential_storage_enabled(session, FALSE);
    GtkWidget *wv = GTK_WIDGET(g_object_new(
        WEBKIT_TYPE_WEB_VIEW,
        "network-session", session,
        NULL
    ));
    g_object_unref(session);

    WebKitSettings *settings = webkit_web_view_get_settings(WEBKIT_WEB_VIEW(wv));
    if (settings) {
        webkit_settings_set_enable_smooth_scrolling(settings, TRUE);
        webkit_settings_set_enable_back_forward_navigation_gestures(settings, FALSE);
        webkit_settings_set_enable_javascript(settings, TRUE);
        webkit_settings_set_enable_developer_extras(settings, FALSE);
        webkit_settings_set_allow_file_access_from_file_urls(settings, FALSE);
        webkit_settings_set_allow_universal_access_from_file_urls(settings, FALSE);
    }
    // Block all external/drag-and-drop navigations so the engram JS bridge is never exposed
    g_signal_connect(wv, "decide-policy", G_CALLBACK(engram_webkit_editor_nav_policy), NULL);
    return wv;
}

static inline GtkWidget *engram_webkit_auth_view_new(void) {
    // Dedicated ephemeral session for Apple ID sign-in so cookies/tokens never persist to disk
    WebKitNetworkSession *session = webkit_network_session_new_ephemeral();
    webkit_network_session_set_persistent_credential_storage_enabled(session, FALSE);
    GtkWidget *wv = GTK_WIDGET(g_object_new(
        WEBKIT_TYPE_WEB_VIEW,
        "network-session", session,
        NULL
    ));
    g_object_unref(session);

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

static inline void engram_webkit_load_uri(GtkWidget *wv, const char *uri) {
    webkit_web_view_load_uri(WEBKIT_WEB_VIEW(wv), uri);
}

static inline void engram_webkit_uri_notify_trampoline(
    GObject *obj,
    GParamSpec *pspec,
    gpointer user_data
) {
    (void)pspec;
    EngramWebBridge *b = (EngramWebBridge *)user_data;
    if (!b || !b->cb || !obj) return;
    const char *uri = webkit_web_view_get_uri(WEBKIT_WEB_VIEW(obj));
    if (uri) {
        b->cb(uri, b->ctx);
    }
}

static inline gboolean engram_webkit_nav_policy_trampoline(
    WebKitWebView *web_view,
    WebKitPolicyDecision *decision,
    WebKitPolicyDecisionType decision_type,
    gpointer user_data
) {
    (void)web_view;
    EngramWebBridge *b = (EngramWebBridge *)user_data;
    if (!b || !b->cb) return FALSE;
    if (decision_type == WEBKIT_POLICY_DECISION_TYPE_NEW_WINDOW_ACTION) {
        webkit_policy_decision_ignore(decision);
        return TRUE;
    }
    if (decision_type == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) {
        WebKitNavigationAction *action = webkit_navigation_policy_decision_get_navigation_action(
            WEBKIT_NAVIGATION_POLICY_DECISION(decision)
        );
        if (action) {
            WebKitURIRequest *req = webkit_navigation_action_get_request(action);
            const char *uri = req ? webkit_uri_request_get_uri(req) : NULL;
            if (uri) {
                int is_callback =
                    strncmp(uri, "https://engram.local/cloudkit-auth", 34) == 0 ||
                    strncmp(uri, "https://engram.local/auth", 25) == 0;
                if (is_callback) {
                    b->cb(uri, b->ctx);
                    webkit_policy_decision_ignore(decision);
                    return TRUE;
                }
                if (strncmp(uri, "https://", 8) != 0 && strcmp(uri, "about:blank") != 0) {
                    webkit_policy_decision_ignore(decision);
                    return TRUE;
                }
                b->cb(uri, b->ctx);
            }
        }
    }
    return FALSE;
}

static inline void engram_webkit_connect_auth_callback(
    GtkWidget *wv,
    EngramWebMsgCallback cb,
    void *ctx,
    GDestroyNotify destroy
) {
    // Primary hook: intercept redirect navigation before DNS fails on custom callback hosts
    EngramWebBridge *b1 = g_new0(EngramWebBridge, 1);
    b1->ctx = ctx;
    b1->destroy = destroy;
    b1->cb = cb;
    g_signal_connect_data(
        wv,
        "decide-policy",
        G_CALLBACK(engram_webkit_nav_policy_trampoline),
        b1,
        engram_web_bridge_free,
        0
    );

    // Secondary hook: notify::uri without double-freeing ctx
    EngramWebBridge *b2 = g_new0(EngramWebBridge, 1);
    b2->ctx = ctx;
    b2->destroy = NULL;
    b2->cb = cb;
    g_signal_connect_data(
        wv,
        "notify::uri",
        G_CALLBACK(engram_webkit_uri_notify_trampoline),
        b2,
        engram_web_bridge_free,
        0
    );
}

static inline void engram_webkit_eval_js(GtkWidget *wv, const char *script) {
    webkit_web_view_evaluate_javascript(WEBKIT_WEB_VIEW(wv), script, -1, NULL, NULL, NULL, NULL, NULL);
}

static inline void engram_webkit_set_zoom_level(GtkWidget *wv, gdouble zoom_level) {
    if (!wv) return;
    webkit_web_view_set_zoom_level(WEBKIT_WEB_VIEW(wv), zoom_level);
}

#endif
