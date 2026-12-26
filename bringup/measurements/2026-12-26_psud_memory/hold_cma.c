/* hold_cma MB SECONDS : takes MB of the contiguous area through the dma-buf heap psud uses, in pieces of 1 MB, and gives all but the middle MB back at once with "pin": what one page
   that cannot be moved does to psud's 512 MB. hold_cma pin SECONDS  |  hold_cma MB SECONDS */
#include <dirent.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>
struct a { uint64_t len; uint32_t fd, fd_flags; uint64_t heap_flags; };
int main(int n, char **v) {
    char path[300] = ""; DIR *d = opendir("/dev/dma_heap"); struct dirent *e;
    while (d && (e = readdir(d))) if (e->d_name[0] != '.' && strcmp(e->d_name, "system")) snprintf(path, sizeof path, "/dev/dma_heap/%s", e->d_name);
    int h = open(path, O_RDONLY), pin = !strcmp(v[1], "pin"), want = pin ? 1024 : atoi(v[1]), got = 0, fds[1024];
    if (h < 0 || n < 3) { perror(path); return 1; }
    for (; got < want; got++) {
        struct a a = { 1 << 20, 0, O_RDWR | O_CLOEXEC, 0 };
        if (ioctl(h, 0xc0184800, &a) < 0) break;
        fds[got] = a.fd;
    }
    int keep = got;
    if (pin) { for (int i = 0; i < got; i++) if (i != got / 2) close(fds[i]); keep = 1; }
    printf("took %d MB, holding %d MB\n", got, keep); fflush(stdout); sleep(atoi(v[2])); return 0;
}
