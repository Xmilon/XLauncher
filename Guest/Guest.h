@import UIKit;

/// ~/Library/XLauncher in XLauncher's own home, not the IPA app's.
NSString *XLSharedFolder(void);
/// Folder name of the running IPA app, such as Game.app. Nil in LiveContainer's interface.
NSString *XLGuestID(void);
/// The running IPA app's name, as on its icon.
NSString *XLGuestName(void);
/// Replaces a method and returns the original.
IMP XLReplace(Class cls, SEL selector, id block);
/// Asks a yes-or-no question on a card above the app. The symbol is an SF Symbol name; then runs on the main thread.
void XLAsk(NSString *symbol, NSString *title, NSString *message, NSString *no, NSString *yes, void (^then)(BOOL yes));
/// A short message at the top of the screen.
void XLShowToast(NSString *text);
/// Adds a view above the app that takes its own touches.
void XLAddOverlay(UIView *view);
/// The running IPA app's name, as on its icon.
NSString *XLGuestName(void);
/// How long turning on JIT took, for the stats box.
void XLNoteJITSetup(double seconds);
