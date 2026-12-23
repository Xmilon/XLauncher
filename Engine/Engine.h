// What XLauncher uses from LiveContainer's interface library, without showing that interface.
@import Foundation;
#import "../Debugger/XLHelper.h"
#import "Scene.h"

NS_ASSUME_NONNULL_BEGIN

/// Unpacks an .ipa. 0 on success.
int XLExtract(NSString *file, NSString *folder, NSProgress *progress);
/// Makes an app loadable and signs it with the imported certificate when its signature is not valid.
void XLSignApp(NSString *bundlePath, BOOL isNew, void (^finished)(NSString *_Nullable error));
BOOL XLHasCertificate(void);
/// Signs an app folder with the imported certificate and the profiles inside it, to install it with iOS. Nil when it worked.
NSString *_Nullable XLSignForInstall(NSString *app);
/// Signs one library with the imported certificate, so that apps inside XLauncher can load it. Nil when it worked.
NSString *_Nullable XLSignLibrary(NSString *path);
/// The imported certificate in DER form, to find it on the Apple account. Nil when there is none.
NSData *_Nullable XLCertificateDER(void);
/// Returns what went wrong, or nil.
NSString *_Nullable XLImportCertificate(NSData *p12, NSString *password);

NS_ASSUME_NONNULL_END
