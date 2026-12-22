// Tells our own apps where to write what XLauncher's widgets show for them.
// An app writes {"title": "...", "text": "..."} to the path in the XLAUNCHER_WIDGET environment variable.
// It is in the app's own data folder: the switcher's helper process may only write there, and XLauncher reads it from there.
#import "Guest.h"

__attribute__((constructor)) static void XLOfferWidget(void) {
    if (!XLGuestID()) return;
    NSString *file = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/XLauncher-widget.json"]; // WidgetData.newsFile
    setenv("XLAUNCHER_WIDGET", file.fileSystemRepresentation, 1);
}
