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
 * The motor is a plain ERM driven through a regulator, so it needs a longer
 * pulse (~100 ms) to spin up and be perceived; the pulse length can be tuned
 * at runtime by writing milliseconds to /tmp/vibrator_touchd_ms.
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
#define DEFAULT_PULSE_MS 100
#define DEBOUNCE_MS 60

static void write_str(const char* path, const char* s) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return;
    ssize_t r = write(fd, s, strlen(s));
    (void)r;
    close(fd);
}

static int get_pulse_ms(void) {
    int fd = open(PULSE_FILE, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return DEFAULT_PULSE_MS;
    char buf[16] = {0};
    ssize_t n = read(fd, buf, sizeof(buf) - 1);
    close(fd);
    if (n <= 0) return DEFAULT_PULSE_MS;
    int v = atoi(buf);
    if (v < 10) return DEFAULT_PULSE_MS;
    if (v > 1000) v = 1000;
    return v;
}

static void vibe_pulse(int ms) {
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
                    last_pulse = t;
                    vibe_pulse(get_pulse_ms());
                }
            }
        }
        close(fd);
    }
    return 0;
}
