// SPDX-FileCopyrightText: 2026 Romain d'Alverny
// SPDX-License-Identifier: MIT
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/** Setting value meaning "never set by the user": Core applies its default. */
#define DESGRANA_UNSET (-1)

/**
 * Return 1 when an update check is due, 0 otherwise (Core's policy and defaults).
 * enabled / interval_days: DESGRANA_UNSET when not set.
 * last_check_epoch: 0 when never checked.
 */
int32_t desgrana_update_due(
    int32_t enabled,
    int32_t interval_days,
    int64_t last_check_epoch
);

/** Core's update-check defaults (enabled: 0/1), for displaying unset settings. */
void desgrana_update_defaults(
    int32_t *out_enabled,
    int32_t *out_interval_days
);

/**
 * Fetch the remote version feed and report the result via callback.
 * Designed to be called from a background thread - blocks until the HTTP
 * response arrives (or the request fails).
 *
 * callback is invoked exactly once:
 *   - latest_version / notes / url are non-NULL when a newer version exists.
 *   - All three are NULL when current is up to date or on network error.
 */
void desgrana_check_update(
    const char *current_version,
    void      (*callback)(const char *latest_version,
                          const char *notes,
                          const char *url,
                          void       *user_data),
    void       *user_data
);

/** Which DAW a session file is generated for. */
typedef enum {
    DESGRANA_DAW_REAPER   = 0,  /* generateRPP            → .rpp           */
    DESGRANA_DAW_ARDOUR   = 1,  /* generateArdourSession  → .ardour        */
    DESGRANA_DAW_AUDACITY = 2   /* generateAudacityLOF    → .lof (+ .txt)  */
} desgrana_daw_kind;

/* ---------------------------------------------------------------------------
 * Session handle
 *
 * One opaque handle per loaded session. Pairing and naming rules stay in Core:
 * the caller reads the track list back after each edit instead of keeping its own
 * copy. Not thread-safe: do not edit a session while a split runs.
 * ------------------------------------------------------------------------- */

typedef struct desgrana_session desgrana_session;

/** Whether desgrana_session_split also writes <output_dir>/<prefix>report.json. */
typedef enum {
    DESGRANA_REPORT_NONE = 0,
    DESGRANA_REPORT_JSON = 1
} desgrana_report;

/**
 * Load a session folder or a single WAV, with its SE_LOG and the snapshot found
 * in the folder. Returns NULL on error (err_buf filled). Free with desgrana_session_close.
 */
desgrana_session *desgrana_session_open(
    const char *path,
    char       *err_buf,            /* nullable */
    int32_t     err_len
);

/** Release a handle. NULL is ignored. */
void desgrana_session_close(desgrana_session *session);

/** Apply a .snap/.scn file, clearing manual pair edits. Returns -1 if it does not parse. */
int32_t desgrana_session_load_snap(desgrana_session *session, const char *snap_path);

/** Channel count: from SE_LOG, else from the first WAV header. */
int32_t desgrana_session_channels(desgrana_session *session);

/** Duration in seconds, 0 if unknown. */
double desgrana_session_duration(desgrana_session *session);

/** Take files found, and takes the recorder logged in SE_LOG (0 without it). */
void desgrana_session_takes(desgrana_session *session, int32_t *out_found, int32_t *out_expected);

/** Snapshot color of a channel as 0xRRGGBB; -1 when it has none. */
int32_t desgrana_session_channel_color(desgrana_session *session, int32_t channel);

/** 1 if a snapshot is applied, 0 otherwise. */
int32_t desgrana_session_has_snap(desgrana_session *session);

/** Scene name, else the file name for a single WAV, else NONAME_<yyMMddHH>. */
void desgrana_session_name(desgrana_session *session, char *buf, int32_t len);

/** Snapshot found near the session but not applied, "" if none. */
void desgrana_session_suggested_snap(desgrana_session *session, char *buf, int32_t len);

/**
 * Track list: stereo pairs and mono channels, ordered by first channel.
 * desgrana_session_track fills one row: out_right is 0 for a mono track, label is
 * the display name ("OH" for OH_L/OH_R, "" when unnamed). Returns -1 when index
 * is out of range.
 */
int32_t desgrana_session_track_count(desgrana_session *session);
int32_t desgrana_session_track(
    desgrana_session *session,
    int32_t  index,
    int32_t *out_left,             /* nullable */
    int32_t *out_right,            /* nullable */
    char    *label_buf,            /* nullable */
    int32_t  label_len
);

/**
 * The channel a mono channel would pair with: its next channel if mono, else its
 * previous one. 0 when the channel is paired or has no mono neighbor.
 */
int32_t desgrana_session_link_partner(desgrana_session *session, int32_t channel);

/** Unlink the pair whose left channel is `channel`, or link a mono channel with its link partner. */
void desgrana_session_toggle_link(desgrana_session *session, int32_t channel);

/** Returned by desgrana_session_split when cancel_cb stopped it. */
#define DESGRANA_SPLIT_CANCELLED (-2)

/**
 * Split with the session's current pairs and names. Also writes the marker
 * sidecars (.txt, .mid) when the session has markers.
 *
 * prefix: empty or NULL selects short file names (Kick.wav), otherwise
 *   <prefix>chNN_<name>.wav.
 * progress_cb: called during the split with (current_take, total_takes, fraction,
 *   user_data). fraction is in [0, 1]; it is frame-accurate when SE_LOG.BIN is
 *   present, otherwise it advances per completed take. May be NULL.
 * cancel_cb: called before each block of about 2 MB with user_data; a non-zero
 *   return stops the split. May be NULL. Can be driven from another thread.
 * out_silent_skipped / out_kept_mono / out_kept_stereo: receive the number of silent
 *   tracks skipped and of mono and stereo files written.
 * report: DESGRANA_REPORT_JSON also writes <output_dir>/<prefix>report.json (formats,
 *   takes, extractions with provenance, markers, skipped tracks); out_report_path
 *   then receives its absolute path.
 *
 * A failed or cancelled split removes the files it wrote.
 *
 * Returns 0 on success, DESGRANA_SPLIT_CANCELLED when cancelled, -1 on error
 * (err_buf filled).
 */
int32_t desgrana_session_split(
    desgrana_session *session,
    const char    *output_path,
    const char    *prefix,             /* nullable */
    void         (*progress_cb)(int32_t take, int32_t total, double fraction, void *user_data),
    int32_t      (*cancel_cb)(void *user_data),
    void          *user_data,
    int32_t       *out_silent_skipped, /* nullable */
    int32_t       *out_kept_mono,      /* nullable */
    int32_t       *out_kept_stereo,    /* nullable */
    char          *err_buf,            /* nullable */
    int32_t        err_len,
    int32_t        report,             /* desgrana_report */
    char          *out_report_path,    /* nullable */
    int32_t        out_report_len
);

/**
 * Bytes an Ardour export would copy into the session's media folder
 * (<output_dir>/interchange/<name>/audiofiles): 0 before any split, or once copied.
 * Show it to the user before exporting.
 */
int64_t desgrana_session_ardour_copy_bytes(desgrana_session *session);

/**
 * Items in the way of an Ardour export: another session's folder in interchange
 * (Ardour then refuses to open), or media files that are not copies of the last
 * split. 0 before any split. While non-zero, the Ardour export fails.
 */
int32_t desgrana_session_ardour_conflicts(desgrana_session *session);

/** Delete those items, after the user agreed. Returns 0, or -1 on error (err_buf filled). */
int32_t desgrana_session_remove_ardour_conflicts(
    desgrana_session *session,
    char    *err_buf,                  /* nullable */
    int32_t  err_len
);

/**
 * Generate a DAW session for the files written by the last desgrana_session_split,
 * with the snapshot's track colors and the SE_LOG markers. For Ardour, the files are
 * first copied into the session's media folder, so the session still opens after
 * its folder moves; this can take a while.
 *
 * Returns 0 on success, -1 before any split or on error (err_buf filled).
 */
int32_t desgrana_session_export_daw(
    desgrana_session *session,
    int32_t  daw_kind,                 /* desgrana_daw_kind */
    char    *out_session_path,         /* nullable */
    int32_t  out_path_len,
    char    *err_buf,                  /* nullable */
    int32_t  err_len
);

#ifdef __cplusplus
}
#endif
