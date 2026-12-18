#import "PaperboatPrivate.h"
#import <dlfcn.h>

int PaperboatCursorSeed(void) {
    static int (*seed)(void) = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        seed = dlsym(RTLD_DEFAULT, "CGSCurrentCursorSeed");
    });
    return seed ? seed() : -1;
}

pid_t PaperboatResponsiblePID(pid_t pid) {
    static pid_t (*responsible)(pid_t) = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        responsible = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
    });
    pid_t result = responsible ? responsible(pid) : pid;
    return result > 0 ? result : pid;
}
