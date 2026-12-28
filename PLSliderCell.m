#import <Preferences/Preferences.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>

#import "PLSliderCell.h"

@interface PSTableCell (PLSliderCell)
+ (Class)alternativeCellClass;
@end

@interface PSControlTableCell (PLSliderCell)
- (UIControl *)newControl;
@end

// Preferences swaps PSSliderTableCell for its alternativeCellClass even when a specifier asks for
// it by name, so the original is only reachable through a subclass that offers no alternative.
@interface PLSliderCell : PSSliderTableCell
@end

@implementation PLSliderCell {
    // Owned by the cell as its accessory view. nil when the row does not ask for its value.
    UILabel *_valueLabel;
}

+ (Class)alternativeCellClass {
    return Nil;
}

- (void)dealloc {
    [_valueLabel release];
    [super dealloc];
}

- (UIControl *)newControl {
    UIControl *control = [super newControl];
    [control addTarget:self action:@selector(pl_updateValueLabel) forControlEvents:UIControlEventValueChanged];
    // A segmented slider settles on its segment after the finger is lifted.
    [control addTarget:self
                action:@selector(pl_sliderReleased)
      forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return control;
}

- (void)refreshCellContentsWithSpecifier:(PSSpecifier *)specifier {
    [super refreshCellContentsWithSpecifier:specifier];
    [self pl_configureValueLabelForSpecifier:specifier];
}

- (void)setValue:(id)value {
    [super setValue:value];
    [self pl_updateValueLabel];
}

- (void)pl_sliderReleased {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self pl_updateValueLabel];
        // Commits now rather than at the next touch, which is when the number used to appear.
        [CATransaction flush];
    });
}

// UISlider still accepts setShowValue:, but its iOS 27 appearance no longer draws the number. As
// an accessory view the label makes the content view, and the slider pinned to it, narrower.
- (void)pl_configureValueLabelForSpecifier:(PSSpecifier *)specifier {
    if (![[specifier propertyForKey:@"showValue"] boolValue]) {
        if (_valueLabel != nil) {
            self.accessoryView = nil;
            [_valueLabel release];
            _valueLabel = nil;
        }
        return;
    }

    if (_valueLabel == nil) {
        _valueLabel = [[UILabel alloc] init];
        _valueLabel.font = [UIFont monospacedDigitSystemFontOfSize:17 weight:UIFontWeightRegular];
        _valueLabel.textAlignment = NSTextAlignmentRight;
        _valueLabel.textColor = UIColor.labelColor;
    }

    // Wide enough for the longest value, so the slider does not change length while dragging.
    BOOL segmented = [[specifier propertyForKey:@"isSegmented"] boolValue];
    CGFloat width = 0;
    for (NSString *key in @[@"min", @"max"]) {
        NSString *text = [NSString stringWithFormat:segmented ? @"%.0f" : @"%.2f",
                          [[specifier propertyForKey:key] doubleValue]];
        width = MAX(width, [text sizeWithAttributes:@{NSFontAttributeName: _valueLabel.font}].width);
    }
    _valueLabel.frame = CGRectMake(0, 0, MAX(ceil(width), 30), 24);
    _valueLabel.adjustsFontSizeToFitWidth = YES;
    if (self.accessoryView != _valueLabel) self.accessoryView = _valueLabel;
    [self pl_updateValueLabel];
}

- (void)pl_updateValueLabel {
    if (_valueLabel == nil || ![self.control isKindOfClass:UISlider.class]) return;
    // At most two decimals, and none that are zero: 6, 0.5, 0.25.
    long long hundredths = llround(((UISlider *)self.control).value * 100.0);
    int decimals = hundredths % 100 == 0 ? 0 : (hundredths % 10 == 0 ? 1 : 2);
    _valueLabel.text = [NSString stringWithFormat:@"%.*f", decimals, hundredths / 100.0];
    // On iOS 27 the new text is not drawn until something else on screen changes, so a drag ended
    // with the old number still showing. Asking for a redraw puts it on screen.
    [_valueLabel setNeedsDisplay];
}

@end

NSUInteger PLRestoreSliderCells(NSArray *specifiers, NSBundle *bundle) {
    // Asked of the class rather than of the version: no alternative means the original is in use.
    if (![PSSliderTableCell respondsToSelector:@selector(alternativeCellClass)]) return 0;
    if ([PSSliderTableCell alternativeCellClass] == Nil) return 0;

    NSString *path = bundle.bundlePath;
    if (path == nil || bundle == NSBundle.mainBundle || [path hasPrefix:@"/System/"]) return 0;

    NSUInteger restored = 0;
    for (PSSpecifier *specifier in specifiers) {
        if (specifier.cellType != PSSliderCell) continue;
        if ([specifier propertyForKey:PSCellClassKey] != nil) continue;
        [specifier setProperty:[PLSliderCell class] forKey:PSCellClassKey];
        restored++;
    }
    return restored;
}
