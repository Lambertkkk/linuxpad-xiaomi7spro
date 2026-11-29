// libx11_unix_fix.c
//
// 让容器内的 X11 客户端能连上 Lorie 的 X server。
//
// 背景（2026-11-27 平板实测结论）：
//   Lorie 在 files/tmp/.X11-unix/ 下创建的是「实体 socket」X0。
//   Debian 的 libxcb 会优先尝试「抽象 socket」(@/tmp/.X11-unix/X0)，
//   而抽象地址在 Android SELinux 下被拒绝（EACCES），导致
//   "cannot open display :0"。
//
// 本 shim 的做法：把「抽象地址」改写成「实体路径」。
//   客户端请求 @/tmp/.X11-unix/X<n>  →  改写成 /tmp/.X11-unix/X<n>
//   实体路径能正常连上，桌面因此可用。
//
// 注意：方向不能反过来。曾误改为「实体 → 抽象」，结果把所有正常连接
//   都改写成被 SELinux 拒绝的抽象地址，桌面全黑、组件报 Cannot open display。
//   其它一切连接原样放行，不做任何干预。

#define _GNU_SOURCE
#include <dlfcn.h>
#include <stddef.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>

int connect(int sockfd, const struct sockaddr *addr, socklen_t addrlen) {
    static int (*real_connect)(int, const struct sockaddr *, socklen_t) = NULL;
    if (!real_connect) {
        real_connect = (int (*)(int, const struct sockaddr *, socklen_t))dlsym(RTLD_NEXT, "connect");
    }
    if (!real_connect) {
        return -1;
    }

    if (addr && addr->sa_family == AF_UNIX && addrlen > sizeof(sa_family_t) + 1) {
        const struct sockaddr_un *un = (const struct sockaddr_un *)addr;

        /* 只处理「抽象地址 @/tmp/.X11-unix/X<n>」这一种情况。 */
        if (un->sun_path[0] == '\0' &&
            strncmp(un->sun_path + 1, "/tmp/.X11-unix/X", 16) == 0) {

            size_t name_len = strnlen(un->sun_path + 1, sizeof(un->sun_path) - 2);

            struct sockaddr_un fixed;
            memset(&fixed, 0, sizeof(fixed));
            fixed.sun_family = AF_UNIX;

            /* 抽象地址去掉前导 '\0' 后就是实体路径。 */
            if (name_len == 0 || name_len >= sizeof(fixed.sun_path)) {
                return real_connect(sockfd, addr, addrlen);
            }
            memcpy(fixed.sun_path, un->sun_path + 1, name_len);

            socklen_t fixed_len =
                (socklen_t)(offsetof(struct sockaddr_un, sun_path) + name_len + 1);

            return real_connect(sockfd, (const struct sockaddr *)&fixed, fixed_len);
        }
    }

    return real_connect(sockfd, addr, addrlen);
}
