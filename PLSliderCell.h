#import <Foundation/Foundation.h>

#ifdef __cplusplus
extern "C" {
#endif

// Gives the slider rows of a tweak's page Apple's original slider cell back on iOS 27, where the
// replacement ignores showValue and fills a segmented track from the wrong end. Rows that name a
// cellClass of their own and pages that belong to the system are left alone, and nothing happens
// on a release that still uses the original cell. Returns the number of rows changed.
NSUInteger PLRestoreSliderCells(NSArray *specifiers, NSBundle *bundle);

#ifdef __cplusplus
}
#endif
