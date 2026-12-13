// Guest init. Writes the disk with O_DIRECT, so nothing is cached in the guest,
// and keeps checking that it reads back what the disk has acknowledged.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

#define BS 4096
#define REGION 256

static int fd;
static uint64_t *buf;
static uint64_t expected[3 * REGION];

static void die(const char *what) {
    printf("GUEST ERROR %s: %m\n", what);
    for (;;) pause();
}
static void put(int block, uint64_t gen) {
    for (int i = 0; i < BS / 8; i++) buf[i] = gen;
    if (pwrite(fd, buf, BS, (off_t)block * BS) != BS) die("write");
    expected[block] = gen;
}
int main(void) {
    const char *name[3] = {"flushed", "unflushed", "running"};
    mkdir("/dev", 0755);
    mount("dev", "/dev", "devtmpfs", 0, "");
    int c = open("/dev/console", O_RDWR);
    dup2(c, 0); dup2(c, 1); dup2(c, 2);
    setvbuf(stdout, NULL, _IOLBF, 0);
    fd = open("/dev/vda", O_RDWR | O_DIRECT);
    if (fd < 0) die("open");
    if (posix_memalign((void **)&buf, BS, BS)) die("alloc");

    for (int b = 0; b < 3 * REGION; b++) put(b, 1);
    for (int b = 0; b < REGION; b++) put(b, 2);
    if (fsync(fd)) die("fsync");
    // From here on the guest never flushes.
    for (int b = REGION; b < 2 * REGION; b++) put(b, 2);
    printf("GUEST READY\n");

    uint64_t gen = 2;
    for (uint64_t scan = 0;; scan++) {
        for (int i = 0; i < 16; i++, gen++) put(2 * REGION + gen % REGION, gen);
        int bad[3] = {0};
        uint64_t want[3] = {0}, got[3] = {0};
        for (int b = 0; b < 3 * REGION; b++) {
            if (pread(fd, buf, BS, (off_t)b * BS) != BS) die("read");
            if (buf[0] != expected[b]) {
                int r = b / REGION;
                bad[r]++; want[r] = expected[b]; got[r] = buf[0];
            }
        }
        printf("SCAN %lu", scan);
        for (int r = 0; r < 3; r++) {
            printf(" %s_stale=%d/%d", name[r], bad[r], REGION);
            if (bad[r]) printf("(wrote %lu, read %lu)", want[r], got[r]);
        }
        printf("\n");
        usleep(50000);
    }
}
