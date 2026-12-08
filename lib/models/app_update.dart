class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.changelog,
    required this.releaseUrl,
    this.apkUrl,
  });

  final String version;
  final String changelog;
  final Uri releaseUrl;
  final Uri? apkUrl;
}
