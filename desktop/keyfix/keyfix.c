/*
 * deskpod-keyfix: lightweight X11/XTest helper for browser-streamed desktops.
 *
 * When switching tabs or windows in a Selkies browser session, modifier keys
 * (Shift/Ctrl/Alt/Super) can occasionally miss their key-up event and remain
 * stuck inside Xorg. This helper detects stuck modifiers via XQueryKeymap,
 * releases them cleanly with XTestFakeKeyEvent, and resets XKB group/latches.
 *
 * License: MIT
 */

#include <X11/XKBlib.h>
#include <X11/Xlib.h>
#include <X11/extensions/XTest.h>
#include <X11/keysym.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    const char *name;
    KeySym sym;
} ModEntry;

static const ModEntry MODIFIERS[] = {
    {"Shift_L",          XK_Shift_L},
    {"Shift_R",          XK_Shift_R},
    {"Control_L",        XK_Control_L},
    {"Control_R",        XK_Control_R},
    {"Alt_L",            XK_Alt_L},
    {"Alt_R",            XK_Alt_R},
    {"Meta_L",           XK_Meta_L},
    {"Meta_R",           XK_Meta_R},
    {"Super_L",          XK_Super_L},
    {"Super_R",          XK_Super_R},
    {"ISO_Level3_Shift", XK_ISO_Level3_Shift},
};

static int key_is_down(const char keymap[32], KeyCode code) {
    if (code == 0) {
        return 0;
    }
    return (keymap[code / 8] & (1 << (code % 8))) != 0;
}

static void print_usage(const char *prog) {
    printf("Usage: %s [--reset | --status | --help]\n", prog);
    printf("  --reset   Release any stuck X11 modifier keys and reset XKB group (default)\n");
    printf("  --status  Display current XKB state and held modifier keys\n");
    printf("  --help    Show this help message\n");
}

int main(int argc, char **argv) {
    int mode_status = 0;

    if (argc > 1) {
        if (strcmp(argv[1], "--help") == 0 || strcmp(argv[1], "-h") == 0) {
            print_usage(argv[0]);
            return 0;
        } else if (strcmp(argv[1], "--status") == 0) {
            mode_status = 1;
        } else if (strcmp(argv[1], "--reset") != 0) {
            fprintf(stderr, "Unknown option: %s\n", argv[1]);
            print_usage(argv[0]);
            return 2;
        }
    }

    Display *dpy = XOpenDisplay(NULL);
    if (!dpy) {
        fprintf(stderr, "deskpod-keyfix: cannot open X display (DISPLAY=%s)\n",
                getenv("DISPLAY") ? getenv("DISPLAY") : "unset");
        return 1;
    }

    char keymap[32];
    XQueryKeymap(dpy, keymap);

    if (mode_status) {
        XkbStateRec state;
        if (XkbGetState(dpy, XkbUseCoreKbd, &state) == Success) {
            printf("XKB group: %d  mods: 0x%02x  latched: 0x%02x  locked: 0x%02x\n",
                   state.group, state.mods, state.latched_mods, state.locked_mods);
        }
        int held = 0;
        for (size_t i = 0; i < sizeof(MODIFIERS) / sizeof(MODIFIERS[0]); ++i) {
            KeyCode code = XKeysymToKeycode(dpy, MODIFIERS[i].sym);
            if (key_is_down(keymap, code)) {
                printf("Held modifier: %s (keycode %u)\n", MODIFIERS[i].name, (unsigned)code);
                held++;
            }
        }
        if (held == 0) {
            printf("No stuck modifier keys detected.\n");
        }
        XCloseDisplay(dpy);
        return 0;
    }

    int ev_base = 0, err_base = 0, major = 0, minor = 0;
    int has_xtest = XTestQueryExtension(dpy, &ev_base, &err_base, &major, &minor);

    int released = 0;
    if (has_xtest) {
        for (size_t i = 0; i < sizeof(MODIFIERS) / sizeof(MODIFIERS[0]); ++i) {
            KeyCode code = XKeysymToKeycode(dpy, MODIFIERS[i].sym);
            if (key_is_down(keymap, code)) {
                XTestFakeKeyEvent(dpy, code, False, CurrentTime);
                released++;
            }
        }
    }

    /* Reset active keyboard group to 0 (US layout) and clear latched modifiers */
    XkbLockGroup(dpy, XkbUseCoreKbd, 0);
    XkbLatchModifiers(dpy, XkbUseCoreKbd, 0xff, 0x00);

    XFlush(dpy);
    XSync(dpy, False);
    XCloseDisplay(dpy);

    if (released > 0) {
        printf("deskpod-keyfix: released %d stuck modifier key(s)\n", released);
    }
    return 0;
}
