#ifndef ENGRAM_CADWAITA_SHIM_H
#define ENGRAM_CADWAITA_SHIM_H

#include <adwaita.h>
#include <gtk/gtk.h>
#include <pango/pango.h>
#include <gio/gio.h>
#include <glib-object.h>

// MARK: - Pointer Cast Helpers (GTK macros aren't imported into Swift)

static inline GtkWidget *engram_as_widget(void *p) { return GTK_WIDGET(p); }
static inline GtkWindow *engram_as_window(void *p) { return GTK_WINDOW(p); }
static inline GtkApplication *engram_as_gtk_application(void *p) { return GTK_APPLICATION(p); }
static inline GApplication *engram_as_g_application(void *p) { return G_APPLICATION(p); }
static inline GObject *engram_as_g_object(void *p) { return G_OBJECT(p); }
static inline GActionMap *engram_as_action_map(void *p) { return G_ACTION_MAP(p); }
static inline GAction *engram_as_action(void *p) { return G_ACTION(p); }
static inline GtkBox *engram_as_box(void *p) { return GTK_BOX(p); }
static inline GtkButton *engram_as_button(void *p) { return GTK_BUTTON(p); }
static inline GtkToggleButton *engram_as_toggle_button(void *p) { return GTK_TOGGLE_BUTTON(p); }
static inline GtkMenuButton *engram_as_menu_button(void *p) { return GTK_MENU_BUTTON(p); }
static inline GtkLabel *engram_as_label(void *p) { return GTK_LABEL(p); }
static inline GtkImage *engram_as_image(void *p) { return GTK_IMAGE(p); }
static inline GtkPasswordEntry *engram_as_password_entry(void *p) { return GTK_PASSWORD_ENTRY(p); }
static inline GtkEditable *engram_as_editable(void *p) { return GTK_EDITABLE(p); }
static inline GtkEntry *engram_as_entry(void *p) { return GTK_ENTRY(p); }
static inline GtkSearchEntry *engram_as_search_entry(void *p) { return GTK_SEARCH_ENTRY(p); }
static inline GtkListBox *engram_as_list_box(void *p) { return GTK_LIST_BOX(p); }
static inline GtkListBoxRow *engram_as_list_box_row(void *p) { return GTK_LIST_BOX_ROW(p); }
static inline GtkScrolledWindow *engram_as_scrolled_window(void *p) { return GTK_SCROLLED_WINDOW(p); }
static inline GtkPaned *engram_as_paned(void *p) { return GTK_PANED(p); }
static inline GtkStack *engram_as_stack(void *p) { return GTK_STACK(p); }
static inline GtkTextView *engram_as_text_view(void *p) { return GTK_TEXT_VIEW(p); }
static inline GtkPopover *engram_as_popover(void *p) { return GTK_POPOVER(p); }
static inline GtkPopoverMenu *engram_as_popover_menu(void *p) { return GTK_POPOVER_MENU(p); }
static inline GtkEventController *engram_as_event_controller(void *p) { return GTK_EVENT_CONTROLLER(p); }
static inline GtkGesture *engram_as_gesture(void *p) { return GTK_GESTURE(p); }
static inline GtkGestureSingle *engram_as_gesture_single(void *p) { return GTK_GESTURE_SINGLE(p); }
static inline GtkStyleProvider *engram_as_style_provider(void *p) { return GTK_STYLE_PROVIDER(p); }
static inline GListModel *engram_as_list_model(void *p) { return G_LIST_MODEL(p); }
static inline GMenuModel *engram_as_menu_model(void *p) { return G_MENU_MODEL(p); }

static inline AdwApplication *engram_as_adw_application(void *p) { return ADW_APPLICATION(p); }
static inline AdwApplicationWindow *engram_as_adw_application_window(void *p) { return ADW_APPLICATION_WINDOW(p); }
static inline AdwToolbarView *engram_as_adw_toolbar_view(void *p) { return ADW_TOOLBAR_VIEW(p); }
static inline AdwHeaderBar *engram_as_adw_header_bar(void *p) { return ADW_HEADER_BAR(p); }
static inline AdwToastOverlay *engram_as_adw_toast_overlay(void *p) { return ADW_TOAST_OVERLAY(p); }
static inline AdwStatusPage *engram_as_adw_status_page(void *p) { return ADW_STATUS_PAGE(p); }
static inline AdwDialog *engram_as_adw_dialog(void *p) { return ADW_DIALOG(p); }
static inline AdwAlertDialog *engram_as_adw_alert_dialog(void *p) { return ADW_ALERT_DIALOG(p); }
static inline AdwPreferencesDialog *engram_as_adw_preferences_dialog(void *p) { return ADW_PREFERENCES_DIALOG(p); }
static inline AdwPreferencesPage *engram_as_adw_preferences_page(void *p) { return ADW_PREFERENCES_PAGE(p); }
static inline AdwPreferencesGroup *engram_as_adw_preferences_group(void *p) { return ADW_PREFERENCES_GROUP(p); }
static inline AdwPreferencesRow *engram_as_adw_preferences_row(void *p) { return ADW_PREFERENCES_ROW(p); }
static inline AdwActionRow *engram_as_adw_action_row(void *p) { return ADW_ACTION_ROW(p); }
static inline AdwExpanderRow *engram_as_adw_expander_row(void *p) { return ADW_EXPANDER_ROW(p); }
static inline AdwComboRow *engram_as_adw_combo_row(void *p) { return ADW_COMBO_ROW(p); }
static inline AdwSwitchRow *engram_as_adw_switch_row(void *p) { return ADW_SWITCH_ROW(p); }
static inline AdwSpinRow *engram_as_adw_spin_row(void *p) { return ADW_SPIN_ROW(p); }
static inline AdwEntryRow *engram_as_adw_entry_row(void *p) { return ADW_ENTRY_ROW(p); }

// MARK: - Signal Connection Helpers (with GClosureNotify cleanup)

typedef void (*EngramVoidCallback)(void *user_data);
typedef gboolean (*EngramBoolCallback)(void *user_data);
typedef void (*EngramPtrCallback)(void *arg1, void *user_data);
typedef void (*EngramMarkSetCallback)(GtkTextBuffer *buf, const GtkTextIter *location, GtkTextMark *mark, void *user_data);
typedef gboolean (*EngramKeyPressedCallback)(GtkEventControllerKey *ctrl, guint keyval, guint keycode, GdkModifierType state, void *user_data);
typedef void (*EngramClickCallback)(GtkGestureClick *gesture, gint n_press, gdouble x, gdouble y, void *user_data);
typedef void (*EngramStringCallback)(const char *str, void *user_data);
typedef void (*EngramFileResultCallback)(const char *path, void *user_data);

typedef struct {
    void *ctx;
    GDestroyNotify destroy;
    union {
        EngramVoidCallback void_cb;
        EngramBoolCallback bool_cb;
        EngramPtrCallback ptr_cb;
        EngramMarkSetCallback mark_cb;
        EngramKeyPressedCallback key_cb;
        EngramClickCallback click_cb;
        EngramStringCallback str_cb;
        EngramFileResultCallback file_cb;
    } fn;
} EngramSignalBridge;

static inline void engram_bridge_free(gpointer data, GClosure *closure) {
    (void)closure;
    EngramSignalBridge *b = (EngramSignalBridge *)data;
    if (b) {
        if (b->destroy && b->ctx) {
            b->destroy(b->ctx);
        }
        g_free(b);
    }
}

static inline void engram_bridge_destroy_notify(gpointer data) {
    engram_bridge_free(data, NULL);
}

static inline void engram_trampoline_void(gpointer instance, gpointer user_data) {
    (void)instance;
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.void_cb) {
        b->fn.void_cb(b->ctx);
    }
}

static inline gboolean engram_trampoline_bool(gpointer instance, gpointer user_data) {
    (void)instance;
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.bool_cb) {
        return b->fn.bool_cb(b->ctx);
    }
    return FALSE;
}

static inline void engram_trampoline_ptr(gpointer instance, gpointer arg1, gpointer user_data) {
    (void)instance;
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.ptr_cb) {
        b->fn.ptr_cb(arg1, b->ctx);
    }
}

static inline void engram_trampoline_action(GSimpleAction *action, GVariant *param, gpointer user_data) {
    (void)action;
    (void)param;
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.void_cb) {
        b->fn.void_cb(b->ctx);
    }
}

static inline void engram_trampoline_notify(GObject *obj, GParamSpec *pspec, gpointer user_data) {
    (void)obj;
    (void)pspec;
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.void_cb) {
        b->fn.void_cb(b->ctx);
    }
}

static inline void engram_trampoline_mark_set(GtkTextBuffer *buf, const GtkTextIter *loc, GtkTextMark *mark, gpointer user_data) {
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.mark_cb) {
        b->fn.mark_cb(buf, loc, mark, b->ctx);
    }
}

static inline gboolean engram_trampoline_key_pressed(GtkEventControllerKey *ctrl, guint keyval, guint keycode, GdkModifierType state, gpointer user_data) {
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.key_cb) {
        return b->fn.key_cb(ctrl, keyval, keycode, state, b->ctx);
    }
    return FALSE;
}

static inline void engram_trampoline_click(GtkGestureClick *gesture, gint n_press, gdouble x, gdouble y, gpointer user_data) {
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.click_cb) {
        b->fn.click_cb(gesture, n_press, x, y, b->ctx);
    }
}

static inline void engram_trampoline_response(AdwAlertDialog *dialog, const char *response, gpointer user_data) {
    (void)dialog;
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.str_cb) {
        b->fn.str_cb(response, b->ctx);
    }
}

static inline gulong engram_connect_void(void *instance, const char *signal, EngramVoidCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.void_cb = cb;
    return g_signal_connect_data(instance, signal, G_CALLBACK(engram_trampoline_void), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_bool(void *instance, const char *signal, EngramBoolCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.bool_cb = cb;
    return g_signal_connect_data(instance, signal, G_CALLBACK(engram_trampoline_bool), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_ptr(void *instance, const char *signal, EngramPtrCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.ptr_cb = cb;
    return g_signal_connect_data(instance, signal, G_CALLBACK(engram_trampoline_ptr), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_notify(void *instance, const char *signal, EngramVoidCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.void_cb = cb;
    return g_signal_connect_data(instance, signal, G_CALLBACK(engram_trampoline_notify), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_action(GSimpleAction *action, EngramVoidCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.void_cb = cb;
    return g_signal_connect_data(action, "activate", G_CALLBACK(engram_trampoline_action), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_mark_set(GtkTextBuffer *buf, EngramMarkSetCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.mark_cb = cb;
    return g_signal_connect_data(buf, "mark-set", G_CALLBACK(engram_trampoline_mark_set), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_key_pressed(GtkEventControllerKey *ctrl, EngramKeyPressedCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.key_cb = cb;
    return g_signal_connect_data(ctrl, "key-pressed", G_CALLBACK(engram_trampoline_key_pressed), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_click_released(GtkGestureClick *gesture, EngramClickCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.click_cb = cb;
    return g_signal_connect_data(gesture, "released", G_CALLBACK(engram_trampoline_click), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_click_pressed(GtkGestureClick *gesture, EngramClickCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.click_cb = cb;
    return g_signal_connect_data(gesture, "pressed", G_CALLBACK(engram_trampoline_click), b, engram_bridge_free, 0);
}

static inline gulong engram_connect_alert_response(AdwAlertDialog *dialog, EngramStringCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.str_cb = cb;
    return g_signal_connect_data(dialog, "response", G_CALLBACK(engram_trampoline_response), b, engram_bridge_free, 0);
}

// MARK: - Main-loop Idle & Timeout Scheduling

static inline gboolean engram_idle_trampoline(gpointer data) {
    EngramSignalBridge *b = (EngramSignalBridge *)data;
    if (b && b->fn.void_cb) {
        b->fn.void_cb(b->ctx);
    }
    return G_SOURCE_REMOVE;
}

static inline guint engram_idle_add(EngramVoidCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.void_cb = cb;
    return g_idle_add_full(G_PRIORITY_DEFAULT_IDLE, engram_idle_trampoline, b, engram_bridge_destroy_notify);
}

static inline guint engram_timeout_add(guint interval_ms, EngramVoidCallback cb, void *ctx, GDestroyNotify destroy) {
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.void_cb = cb;
    return g_timeout_add_full(G_PRIORITY_DEFAULT, interval_ms, engram_idle_trampoline, b, engram_bridge_destroy_notify);
}

// MARK: - CSS & Application Helpers

static inline void engram_css_load_string(GtkCssProvider *provider, const char *css) {
    gtk_css_provider_load_from_string(provider, css);
}

static inline void engram_icon_theme_add_search_path(const char *path) {
    GdkDisplay *display = gdk_display_get_default();
    if (!display) return;
    GtkIconTheme *theme = gtk_icon_theme_get_for_display(display);
    if (theme) {
        gtk_icon_theme_add_search_path(theme, path);
    }
}

static inline void engram_set_app_accels_1(GtkApplication *app, const char *action, const char *accel) {
    const char *accels[2] = { accel, NULL };
    gtk_application_set_accels_for_action(app, action, accels);
}

static inline void engram_set_app_accels_2(GtkApplication *app, const char *action, const char *a1, const char *a2) {
    const char *accels[3] = { a1, a2, NULL };
    gtk_application_set_accels_for_action(app, action, accels);
}

// MARK: - GtkTextTag Variadic-Free Builders

static inline GtkTextTag *engram_buffer_create_tag(GtkTextBuffer *buf, const char *name) {
    return gtk_text_buffer_create_tag(buf, name, NULL);
}

static inline void engram_tag_set_foreground(GtkTextTag *tag, const char *color) {
    g_object_set(G_OBJECT(tag), "foreground", color, NULL);
}

static inline void engram_tag_set_background(GtkTextTag *tag, const char *color) {
    g_object_set(G_OBJECT(tag), "background", color, NULL);
}

static inline void engram_tag_set_paragraph_background(GtkTextTag *tag, const char *color) {
    g_object_set(G_OBJECT(tag), "paragraph-background", color, NULL);
}

static inline void engram_tag_set_family(GtkTextTag *tag, const char *family) {
    g_object_set(G_OBJECT(tag), "family", family, NULL);
}

static inline void engram_tag_set_scale(GtkTextTag *tag, double scale) {
    g_object_set(G_OBJECT(tag), "scale", scale, NULL);
}

static inline void engram_tag_set_weight(GtkTextTag *tag, int weight) {
    g_object_set(G_OBJECT(tag), "weight", weight, NULL);
}

static inline void engram_tag_set_italic(GtkTextTag *tag, gboolean italic) {
    g_object_set(G_OBJECT(tag), "style", italic ? PANGO_STYLE_ITALIC : PANGO_STYLE_NORMAL, NULL);
}

static inline void engram_tag_set_underline(GtkTextTag *tag, gboolean underline) {
    g_object_set(G_OBJECT(tag), "underline", underline ? PANGO_UNDERLINE_SINGLE : PANGO_UNDERLINE_NONE, NULL);
}

static inline void engram_tag_set_strikethrough(GtkTextTag *tag, gboolean strike) {
    g_object_set(G_OBJECT(tag), "strikethrough", strike, NULL);
}

static inline void engram_tag_set_invisible(GtkTextTag *tag, gboolean invisible) {
    g_object_set(G_OBJECT(tag), "invisible", invisible, NULL);
}

static inline void engram_tag_set_left_margin(GtkTextTag *tag, int pixels) {
    g_object_set(G_OBJECT(tag), "left-margin", pixels, NULL);
}

static inline void engram_tag_set_right_margin(GtkTextTag *tag, int pixels) {
    g_object_set(G_OBJECT(tag), "right-margin", pixels, NULL);
}

static inline void engram_tag_set_indent(GtkTextTag *tag, int pixels) {
    g_object_set(G_OBJECT(tag), "indent", pixels, NULL);
}

static inline void engram_tag_set_pixels_above(GtkTextTag *tag, int pixels) {
    g_object_set(G_OBJECT(tag), "pixels-above-lines", pixels, NULL);
}

static inline void engram_tag_set_pixels_below(GtkTextTag *tag, int pixels) {
    g_object_set(G_OBJECT(tag), "pixels-below-lines", pixels, NULL);
}

static inline void engram_tag_set_pixels_inside_wrap(GtkTextTag *tag, int pixels) {
    g_object_set(G_OBJECT(tag), "pixels-inside-wrap", pixels, NULL);
}

static inline void engram_tag_set_size_points(GtkTextTag *tag, double pts) {
    g_object_set(G_OBJECT(tag), "size-points", pts, NULL);
}

static inline void engram_tag_set_background_full_height(GtkTextTag *tag, gboolean full_height) {
    g_object_set(G_OBJECT(tag), "background-full-height", full_height, NULL);
}

// MARK: - Alert Dialog Helpers

static inline void engram_alert_add_2(AdwAlertDialog *dialog, const char *id1, const char *lbl1, const char *id2, const char *lbl2) {
    adw_alert_dialog_add_responses(dialog, id1, lbl1, id2, lbl2, NULL);
}

static inline void engram_alert_add_3(AdwAlertDialog *dialog, const char *id1, const char *lbl1, const char *id2, const char *lbl2, const char *id3, const char *lbl3) {
    adw_alert_dialog_add_responses(dialog, id1, lbl1, id2, lbl2, id3, lbl3, NULL);
}

// MARK: - Async GtkFileDialog Wrappers

static inline void engram_file_select_folder_cb(GObject *source, GAsyncResult *res, gpointer user_data) {
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    GError *err = NULL;
    GFile *file = gtk_file_dialog_select_folder_finish(GTK_FILE_DIALOG(source), res, &err);
    char *path = NULL;
    if (file) {
        path = g_file_get_path(file);
        g_object_unref(file);
    }
    if (err) {
        g_error_free(err);
    }
    if (b && b->fn.file_cb) {
        b->fn.file_cb(path, b->ctx);
    }
    if (path) {
        g_free(path);
    }
    engram_bridge_destroy_notify(b);
}

static inline void engram_file_dialog_select_folder(GtkWindow *parent, const char *title, EngramFileResultCallback cb, void *ctx, GDestroyNotify destroy) {
    GtkFileDialog *dialog = gtk_file_dialog_new();
    gtk_file_dialog_set_title(dialog, title);
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.file_cb = cb;
    gtk_file_dialog_select_folder(dialog, parent, NULL, engram_file_select_folder_cb, b);
    g_object_unref(dialog);
}

static inline void engram_file_open_cb(GObject *source, GAsyncResult *res, gpointer user_data) {
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    GError *err = NULL;
    GFile *file = gtk_file_dialog_open_finish(GTK_FILE_DIALOG(source), res, &err);
    char *path = NULL;
    if (file) {
        path = g_file_get_path(file);
        g_object_unref(file);
    }
    if (err) {
        g_error_free(err);
    }
    if (b && b->fn.file_cb) {
        b->fn.file_cb(path, b->ctx);
    }
    if (path) {
        g_free(path);
    }
    engram_bridge_destroy_notify(b);
}

static inline void engram_file_dialog_open(GtkWindow *parent, const char *title, EngramFileResultCallback cb, void *ctx, GDestroyNotify destroy) {
    GtkFileDialog *dialog = gtk_file_dialog_new();
    gtk_file_dialog_set_title(dialog, title);
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.file_cb = cb;
    gtk_file_dialog_open(dialog, parent, NULL, engram_file_open_cb, b);
    g_object_unref(dialog);
}

static inline void engram_file_save_cb(GObject *source, GAsyncResult *res, gpointer user_data) {
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    GError *err = NULL;
    GFile *file = gtk_file_dialog_save_finish(GTK_FILE_DIALOG(source), res, &err);
    char *path = NULL;
    if (file) {
        path = g_file_get_path(file);
        g_object_unref(file);
    }
    if (err) {
        g_error_free(err);
    }
    if (b && b->fn.file_cb) {
        b->fn.file_cb(path, b->ctx);
    }
    if (path) {
        g_free(path);
    }
    engram_bridge_destroy_notify(b);
}

static inline void engram_file_dialog_save(GtkWindow *parent, const char *title, const char *initial_name, EngramFileResultCallback cb, void *ctx, GDestroyNotify destroy) {
    GtkFileDialog *dialog = gtk_file_dialog_new();
    gtk_file_dialog_set_title(dialog, title);
    if (initial_name && initial_name[0] != '\0') {
        gtk_file_dialog_set_initial_name(dialog, initial_name);
    }
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.file_cb = cb;
    gtk_file_dialog_save(dialog, parent, NULL, engram_file_save_cb, b);
    g_object_unref(dialog);
}

// MARK: - GtkStringList Helper

static inline GtkStringList *engram_string_list_new_empty(void) {
    return gtk_string_list_new(NULL);
}

// MARK: - Clipboard & Popover Helpers

static inline void engram_clipboard_set_text(GtkWidget *widget, const char *text) {
    GdkClipboard *cb = gtk_widget_get_clipboard(widget);
    if (cb) {
        gdk_clipboard_set_text(cb, text);
    }
}

static inline void engram_popover_set_pointing_xy(GtkPopover *popover, int x, int y) {
    GdkRectangle rect = { x, y, 1, 1 };
    gtk_popover_set_pointing_to(popover, &rect);
}

static inline GtkWidget *engram_list_box_remove_all(GtkListBox *list_box) {
    GtkWidget *child;
    while ((child = gtk_widget_get_first_child(GTK_WIDGET(list_box))) != NULL) {
        gtk_list_box_remove(list_box, child);
    }
    return GTK_WIDGET(list_box);
}

static inline void engram_box_remove_all(GtkBox *box) {
    GtkWidget *child;
    while ((child = gtk_widget_get_first_child(GTK_WIDGET(box))) != NULL) {
        gtk_box_remove(box, child);
    }
}

static inline void engram_widget_set_margins(GtkWidget *w, int top, int bottom, int start, int end) {
    gtk_widget_set_margin_top(w, top);
    gtk_widget_set_margin_bottom(w, bottom);
    gtk_widget_set_margin_start(w, start);
    gtk_widget_set_margin_end(w, end);
}

static inline guint engram_gdk_keyval_return(void) { return GDK_KEY_Return; }
static inline guint engram_gdk_keyval_kp_enter(void) { return GDK_KEY_KP_Enter; }
static inline guint engram_gdk_keyval_tab(void) { return GDK_KEY_Tab; }
static inline guint engram_gdk_keyval_iso_left_tab(void) { return GDK_KEY_ISO_Left_Tab; }
static inline guint engram_gdk_keyval_up(void) { return GDK_KEY_Up; }
static inline guint engram_gdk_keyval_down(void) { return GDK_KEY_Down; }
static inline guint engram_gdk_keyval_escape(void) { return GDK_KEY_Escape; }

// MARK: - Desktop Text Scaling Helpers (Omarchy / GNOME text-scaling-factor + gtk-xft-dpi)

static inline GSettings *engram_desktop_interface_settings_new(void) {
    GSettingsSchemaSource *source = g_settings_schema_source_get_default();
    if (!source) return NULL;
    GSettingsSchema *schema = g_settings_schema_source_lookup(source, "org.gnome.desktop.interface", TRUE);
    if (!schema) return NULL;
    gboolean has_key = g_settings_schema_has_key(schema, "text-scaling-factor");
    g_settings_schema_unref(schema);
    if (!has_key) return NULL;
    return g_settings_new("org.gnome.desktop.interface");
}

static inline gdouble engram_desktop_text_scale_factor(GSettings *interface_settings) {
    if (interface_settings) {
        gdouble factor = g_settings_get_double(interface_settings, "text-scaling-factor");
        if (factor >= 0.5 && factor <= 3.0) {
            return factor;
        }
    }
    GtkSettings *gtk_settings = gtk_settings_get_default();
    if (gtk_settings) {
        gint xft_dpi = -1;
        g_object_get(gtk_settings, "gtk-xft-dpi", &xft_dpi, NULL);
        if (xft_dpi > 0) {
            gdouble factor = (gdouble)xft_dpi / (96.0 * 1024.0);
            if (factor >= 0.5 && factor <= 3.0) {
                return factor;
            }
        }
    }
    return 1.0;
}

static inline void engram_trampoline_settings_changed(GSettings *settings, const gchar *key, gpointer user_data) {
    (void)settings;
    (void)key;
    EngramSignalBridge *b = (EngramSignalBridge *)user_data;
    if (b && b->fn.void_cb) {
        b->fn.void_cb(b->ctx);
    }
}

static inline gulong engram_connect_settings_changed(GSettings *settings, const char *detail_signal, EngramVoidCallback cb, void *ctx, GDestroyNotify destroy) {
    if (!settings) return 0;
    EngramSignalBridge *b = g_new0(EngramSignalBridge, 1);
    b->ctx = ctx;
    b->destroy = destroy;
    b->fn.void_cb = cb;
    return g_signal_connect_data(settings, detail_signal, G_CALLBACK(engram_trampoline_settings_changed), b, engram_bridge_free, 0);
}

#endif
