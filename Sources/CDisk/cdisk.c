#include "cdisk.h"
#include <errno.h>
#include <string.h>
#include <sys/disk.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/uio.h>

int cdisk_receive_fd(int sock) {
    char byte[64];
    struct iovec iov = {.iov_base = byte, .iov_len = sizeof byte};
    union {
        struct cmsghdr align;
        char data[CMSG_SPACE(sizeof(int))];
    } control;
    struct msghdr msg = {0};
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control.data;
    msg.msg_controllen = sizeof control.data;

    ssize_t n;
    do { n = recvmsg(sock, &msg, 0); } while (n < 0 && errno == EINTR);
    if (n < 0) return -1;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c; c = CMSG_NXTHDR(&msg, c)) {
        if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS) {
            int fd;
            memcpy(&fd, CMSG_DATA(c), sizeof fd);
            return fd;
        }
    }
    return -1;
}

int cdisk_geometry(int fd, uint32_t *block_size, uint64_t *block_count) {
    if (ioctl(fd, DKIOCGETBLOCKSIZE, block_size) < 0) return -1;
    return ioctl(fd, DKIOCGETBLOCKCOUNT, block_count) < 0 ? -1 : 0;
}

int cdisk_sync(int fd) { return ioctl(fd, DKIOCSYNCHRONIZECACHE) < 0 ? errno : 0; }
