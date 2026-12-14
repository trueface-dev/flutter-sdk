# trueface_liveness_example

Demonstrates how to use the trueface_liveness plugin.

## Running on iOS

The plugin supports iOS through Swift Package Manager only.

The plugin checkout's folder **must be named `trueface_liveness`**. Otherwise Xcode
fails with "unable to override package 'trueface_liveness' because its identity
'...' doesn't match". Clone it like this:

```bash
git clone <repo-url> trueface_liveness
cd trueface_liveness/example && flutter run
```

Apps that install the plugin from pub.dev are not affected.

## Getting Started

This project is a starting point for a Flutter application.

A few resources to get you started if this is your first Flutter project:

- [Learn Flutter](https://docs.flutter.dev/get-started/learn-flutter)
- [Write your first Flutter app](https://docs.flutter.dev/get-started/codelab)
- [Flutter learning resources](https://docs.flutter.dev/reference/learning-resources)

For help getting started with Flutter development, view the
[online documentation](https://docs.flutter.dev/), which offers tutorials,
samples, guidance on mobile development, and a full API reference.
