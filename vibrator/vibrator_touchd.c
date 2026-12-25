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
 * This daemon watches the touchscreen event device and emits a short pulse
 * whenever a finger goes down, which reproduces the tap feedback users expect.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define LED_BRIGHTNESS "/sys/class/leds/vibrator/brightness"
#define PULSE_MS 30

static void write_str(const char* path, const char* s) {
    int fd = open(path, O_WRONLY | O_CLOEXEC);
    if (fd < 0) return;
    ssize_t r = write(fd, s, strlen(s));
    (void)r;
    close(fd);
}

static void vibe_pulse(int ms) {
    write_str(LED_BRIGHTNESS, "100\n");
    usleep(ms * 1000);
    write_str(LED_BRIGHTNESS, "0\n");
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
                vibe_pulse(PULSE_MS);
            }
        }
        close(fd);
    }
    return 0;
}
