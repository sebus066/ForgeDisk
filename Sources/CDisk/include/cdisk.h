#ifndef CDISK_H
#define CDISK_H
#include <stdint.h>

/// Reçoit un descripteur de fichier (SCM_RIGHTS) sur une socket Unix. -1 en cas d'échec.
int cdisk_receive_fd(int sock);
/// Géométrie d'un périphérique bloc. Renvoie 0 si tout va bien, -1 sinon (errno).
int cdisk_geometry(int fd, uint32_t *block_size, uint64_t *block_count);
/// Demande au disque de vider son cache d'écriture. 0 ou errno.
int cdisk_sync(int fd);
#endif
