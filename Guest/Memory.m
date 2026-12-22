// With Developer on, every process with this file logs its own memory use, so tools/phone memory can show it per app.
// iOS 27 no longer gives a computer per-process memory numbers. Apps also write it, and their processor use, to their
// data folder for Debug info and the monitor.
#import "../Debugger/XLHelper.h"
#import <mach/mach.h>
#import <os/log.h>

unsigned long long XLMemoryUse(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) == KERN_SUCCESS ? info.phys_footprint >> 20 : 0;
}

double XLProcessorUse(unsigned *threads) {
    thread_act_array_t list;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &list, &count) != KERN_SUCCESS) return 0;
    double use = 0;
    for (mach_msg_type_number_t i = 0; i < count; i++) {
        thread_basic_info_data_t thread;
        mach_msg_type_number_t size = THREAD_BASIC_INFO_COUNT;
        if (thread_info(list[i], THREAD_BASIC_INFO, (thread_info_t)&thread, &size) == KERN_SUCCESS && !(thread.flags & TH_FLAGS_IDLE))
            use += thread.cpu_usage * 100.0 / TH_USAGE_SCALE;
        mach_port_deallocate(mach_task_self(), list[i]);
    }
    vm_deallocate(mach_task_self(), (vm_address_t)list, count * sizeof(thread_act_t));
    if (threads) *threads = count;
    return use;
}

__attribute__((constructor)) static void XLReportMemory(void) {
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    NSString *file = nil; // XLauncher itself only logs
    if ([NSFileManager.defaultManager fileExistsAtPath:[library stringByAppendingPathComponent:@"XLauncher-developer.plist"]]) // Sources/Developer.swift
        file = [library stringByAppendingPathComponent:@"XLauncher-memory.txt"];
    else if (![NSBundle.mainBundle.bundlePath.lastPathComponent isEqual:@"LiveContainer.app"]) return;
    NSString *marker = file ? nil : [library stringByAppendingPathComponent:@"XLauncher/developer"]; // can be turned on while XLauncher runs
    NSString *name = NSBundle.mainBundle.infoDictionary[@"CFBundleDisplayName"] ?: NSProcessInfo.processInfo.processName;
    os_log_t log = os_log_create("com.xlauncher", "memory");
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_timer(timer, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, NSEC_PER_SEC / 2);
    dispatch_source_set_event_handler(timer, ^{
        if (marker && ![NSFileManager.defaultManager fileExistsAtPath:marker]) return;
        unsigned long long memory = XLMemoryUse();
        os_log(log, "XLMEMORY %{public}@ %d %llu", name, getpid(), memory);
        if (file) [[NSString stringWithFormat:@"%llu %.1f", memory, XLProcessorUse(NULL)] writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
    dispatch_resume(timer);
    static dispatch_source_t keep; keep = timer;
}
