/*
 * vibrator_touchd - minimal haptics daemon for the recovery on op60f9l1.
 *
 * The kernel only exposes the motor as a LED class device
 * (/sys/class/leds/vibrator/brightness, driver: regulator-vibrator):
 * writing a non-zero brightness enables the regulator, writing 0 disables it.
 * The stock Oplus AIDL vibrator HAL cannot drive this device (it expects an
 * input force-feedback device / Oplus sysfs attributes and logs
 * "vibrator device is unknown"), so TWRP's vib->on() calls are no-ops.
 *
 * This daemon watches the touchscreen event device and emits a pulse whenever
 * a finger goes down, which reproduces the tap feedback users expect.
 *
 * The motor is a plain ERM driven through a regulator: it needs roughly
 * 150 ms of drive just to spin up and be felt (30/100 ms pulses are not
 * felt), so a 250 ms pulse is used to leave margin for the cold-start
 * regulator ramp-up (a bare 150 ms pulse was flaky on first touches).
 *
 * Settings integration: TWRP's Settings -> vibration sliders store
 * "tw_button_vibrate" (button/keyboard/action durations, and the
 * "tw_disable_haptics" flag) in /mnt/vendor/persist/TWRP/.twrp_settings
 * (InfoManager binary format: optional u32 file version 0x00010010, then
 * records of [u16 len][name incl NUL][u16 len][value incl NUL]).  Because the
 * TWRP vibrator calls themselves only reach the broken Oplus HAL, this daemon
 * reads that file on every touch:
 *   - tw_disable_haptics != 0        -> no vibration
 *   - tw_button_vibrate == 0         -> no vibration
 *   - tw_button_vibrate == N (1..300)-> pulse = N + 170 ms (so the default
 *                                       slider value 80 gives 250 ms)
 *   - no file / no key               -> 250 ms
 * A debug override still exists: /tmp/vibrator_touchd_ms (milliseconds,
 * highest priority; 0 disables).
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define LED_BRIGHTNESS "/sys/class/leds/vibrator/brightness"
#define PULSE_FILE "/tmp/vibrator_touchd_ms"
#define SETTINGS_FILE "/mnt/vendor/persist/TWRP/.twrp_settings"
#define SETTINGS_VERSION 0x00010010u
#define DEFAULT_PULSE_MS 250
#define SETTINGS_OFFSET_MS 170
#define MAX_PULSE_MS 600
#define DEBOUNCE_MS 60

static void write_str(const char* path, const char* s) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return;
    ssize_t r = write(fd, s, strlen(s));
    (void)r;
    close(fd);
}

/* Returns 1 if a debug override is present, with *ms set (0 = off). */
static int read_debug_override(int* ms) {
    int fd = open(PULSE_FILE, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    char buf[16] = {0};
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return 0;
    int v = atoi(buf);
    if (v < 0) v = 0;
    if (v > 1000) v = 1000;
    *ms = v;
    return 1;
}

/* Parse TWRP's InfoManager settings file.  Returns pulse ms (0 = off), or
 * -1 when the file/key is absent and the built-in default should be used. */
static int read_twrp_settings_ms(void) {
    int fd = open(SETTINGS_FILE, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    char buf[65536];
    ssize_t total = 0;
    for (;;) {
        ssize_t n = read(fd, buf + total, sizeof(buf) - 1 - (size_t)total);
        if (n <= 0) break;
        total += n;
        if (total >= (ssize_t)sizeof(buf) - 1) break;
    }
    close(fd);
    if (total <= 4) return -1;

    const unsigned char* p = (const unsigned char*)buf;
    const unsigned char* end = p + total;
    unsigned int ver = 0;
    memcpy(&ver, p, sizeof(ver));
    if (ver == SETTINGS_VERSION) p += sizeof(ver);

    int disabled = 0;
    int button_ms = -1;
    while (end - p >= 2) {
        unsigned short len;
        memcpy(&len, p, 2);
        p += 2;
        if (len == 0 || len > 512 || p + len > end) break;
        char name[512];
        memcpy(name, p, len);
        name[len - 1] = '\0';
        p += len;
        if (end - p < 2) break;
        unsigned short vlen;
        memcpy(&vlen, p, 2);
        p += 2;
        if (vlen == 0 || vlen > 512 || p + vlen > end) break;
        char value[512];
        memcpy(value, p, vlen);
        value[vlen - 1] = '\0';
        p += vlen;
        if (strcmp(name, "tw_button_vibrate") == 0) {
            button_ms = atoi(value);
        } else if (strcmp(name, "tw_disable_haptics") == 0) {
            if (atoi(value) != 0 || strcasecmp(value, "true") == 0) disabled = 1;
        }
    }
    if (disabled) return 0;
    if (button_ms < 0) return -1;
    if (button_ms == 0) return 0;
    int ms = button_ms + SETTINGS_OFFSET_MS;
    if (ms < 20) ms = 20;
    if (ms > MAX_PULSE_MS) ms = MAX_PULSE_MS;
    return ms;
}

/* Returns 0 when vibration is disabled. */
static int get_pulse_ms(void) {
    int v = 0;
    if (read_debug_override(&v)) return v;
    int s = read_twrp_settings_ms();
    if (s >= 0) return s;
    return DEFAULT_PULSE_MS;
}

static void vibe_pulse(int ms) {
    if (ms <= 0) return;
    write_str(LED_BRIGHTNESS, "100\n");
    usleep(ms * 1000);
    write_str(LED_BRIGHTNESS, "0\n");
}

static long long now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static int find_touch_fd(int* out_index) {
    for (int i = 0; i < 32; i++) {
        char path[64];
        snprintf(path, sizeof(path), "/dev/input/event%d", i);
        int fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0) continue;
        char name[128] = {0};
        if (ioctl(fd, EVIOCGNAME(sizeof(name) - 1), name) >= 0) {
            if (strcasestr(name, "touch") || strcasestr(name, "panel") ||
                strcasestr(name, "tpd")) {
                if (out_index) *out_index = i;
                return fd;
            }
        }
        close(fd);
    }
    return -1;
}

int main(void) {
    long long last_pulse = 0;
    for (;;) {
        int idx = -1;
        int fd = find_touch_fd(&idx);
        if (fd < 0) {
            usleep(500 * 1000);
            continue;
        }
        struct input_event ev;
        for (;;) {
            ssize_t n = read(fd, &ev, sizeof(ev));
            if (n != (ssize_t)sizeof(ev)) {
                usleep(300 * 1000);
                break;
            }
            if (ev.type == EV_KEY && ev.code == BTN_TOUCH && ev.value == 1) {
                long long t = now_ms();
                if (t - last_pulse >= DEBOUNCE_MS) {
                    int ms = get_pulse_ms();
                    if (ms > 0) {
                        last_pulse = t;
                        vibe_pulse(ms);
                    }
                }
            }
        }
        close(fd);
    }
    return 0;
}
