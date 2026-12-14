/* wl_fixes_interface stub for Mesa WSI built against Wayland >= 1.24.
 *
 * PanVK (zenithblue glibc build, Mesa 26.3) references wl_fixes_interface,
 * which Debian 12/13 libwayland-client (1.21/1.23) does not export
 * (added in Wayland 1.24). The X11 WSI path never dereferences this
 * struct, so a minimal placeholder is enough to satisfy the loader.
 * Build WITHOUT -soname so it does not shadow the real libwayland:
 *   gcc -shared -fPIC -o wlfixed_stub.so wlfixed_stub.c
 * Load via LD_PRELOAD together with libx11_unix_fix.so (see vkapp).
 */
struct wl_interface {
    const char *name;
    int version;
    int method_count;
    const struct wl_interface *const *methods;
    int event_count;
    const struct wl_interface *const *events;
};
static const struct wl_interface *const wl_fixes_methods[] = { 0 };
struct wl_interface wl_fixes_interface = { "wl_fixes", 1, 1, wl_fixes_methods, 0, 0 };
