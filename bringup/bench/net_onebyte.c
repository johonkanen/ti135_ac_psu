/* On the card: TCP packets made of fragments of one byte each, which stopped the transmitter for good before patch
 * 0023 (issues.md 13). Listens on port $1; to who connects it sends $2 packets of 16 bytes, each byte sent alone from
 * a page of its own with the socket corked, 5 ms apart, then ends. Run by net_onebyte.py. */
#include <arpa/inet.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/sendfile.h>
#include <sys/socket.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    int one = 1, zero = 0, n = argc > 2 ? atoi(argv[2]) : 500;
    char name[] = "/tmp/onebyteXXXXXX", page[4096];
    int f = mkstemp(name), l = socket(AF_INET, SOCK_STREAM, 0), c;
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(argc > 1 ? atoi(argv[1]) : 5555) };

    unlink(name);
    for (int i = 0; i < 32; i++) {                      /* every second page is used: neighbours could be joined */
        for (int k = 0; k < 4096; k++) page[k] = 'a' + i / 2;
        if (write(f, page, 4096) != 4096) return 1;
    }
    setsockopt(l, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    if (bind(l, (void *)&a, sizeof a) || listen(l, 1)) { perror("listen"); return 1; }
    alarm(60);
    if ((c = accept(l, 0, 0)) < 0) return 1;
    for (int p = 0; p < n; p++) {
        setsockopt(c, IPPROTO_TCP, TCP_CORK, &one, sizeof one);
        for (int i = 0; i < 16; i++) {
            off_t o = i * 8192 + 100;
            if (sendfile(c, f, &o, 1) != 1) { perror("sendfile"); return 1; }
        }
        setsockopt(c, IPPROTO_TCP, TCP_CORK, &zero, sizeof zero);
        usleep(5000);
    }
    close(c);
    return 0;
}
