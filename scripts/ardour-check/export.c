// Splits a session and writes its DAW sessions through the C bridge, as Qt does.
// Usage: export <session_dir> <output_dir> [channel_to_toggle...]
#include <stdio.h>
#include <stdlib.h>
#include "desgrana_bridge.h"

int main(int argc, char **argv) {
    if (argc < 3) {
        fprintf(stderr, "usage: %s <session_dir> <output_dir> [channel...]\n", argv[0]);
        return 2;
    }

    char err[512] = {0};
    desgrana_session *session = desgrana_session_open(argv[1], err, sizeof(err));
    if (!session) {
        fprintf(stderr, "open: %s\n", err);
        return 1;
    }

    for (int i = 3; i < argc; i++) {
        desgrana_session_toggle_link(session, atoi(argv[i]));
    }

    if (desgrana_session_split(session, argv[2], NULL, NULL, NULL, NULL, NULL, NULL, NULL,
                               err, sizeof(err), DESGRANA_REPORT_NONE, NULL, 0) != 0) {
        fprintf(stderr, "split: %s\n", err);
        return 1;
    }

    const desgrana_daw_kind kinds[] = {DESGRANA_DAW_ARDOUR, DESGRANA_DAW_REAPER, DESGRANA_DAW_AUDACITY};
    for (size_t i = 0; i < sizeof(kinds) / sizeof(kinds[0]); i++) {
        char path[4096] = {0};
        if (desgrana_session_export_daw(session, kinds[i], path, sizeof(path), err, sizeof(err)) != 0) {
            fprintf(stderr, "export: %s\n", err);
            return 1;
        }
        printf("%s\n", path);
    }
    desgrana_session_close(session);
    return 0;
}
