# PS-5 Mobile Application

The Flutter application has not been initialized yet. This directory currently contains no Dart source, `pubspec.yaml`, or platform projects. No mobile functionality is being claimed as implemented.

## Future setup

After the mobile scaffold is approved, install Flutter and create the Flutter project in this directory. Configure it to use the same Supabase project as the web application; do not create a separate backend. Use only the public Supabase anon/publishable key in the mobile app. Never bundle the service-role or secret key in an APK.

The mobile client must use the canonical role strings `admin`, `police`, `driver`, and `passenger`. Database RLS and trusted Edge Functions remain the authorization boundary.

Current database and Edge Function status is documented in the repository-root `README.md` and `docs/edge-functions-setup.md`.
