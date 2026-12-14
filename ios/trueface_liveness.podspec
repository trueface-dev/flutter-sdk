#
# trueface_liveness supports iOS through Swift Package Manager only
# (see trueface_liveness/Package.swift). The native TrueFaceLiveness binary is
# distributed by https://github.com/trueface-dev/ios-artifact and is not
# vendored in this plugin.
#
# This podspec exists only so CocoaPods-based apps get a clear error instead of
# a confusing "No such module 'TrueFaceLiveness'" build failure. With Swift
# Package Manager enabled, Flutter resolves this plugin through Package.swift
# and never evaluates this file.
#
raise <<~MSG

  trueface_liveness requires Swift Package Manager on iOS.
  Enable it and rebuild:

    flutter config --enable-swift-package-manager
    flutter clean && flutter run

  See https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers
MSG
