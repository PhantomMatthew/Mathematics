import 'package:url_launcher/url_launcher.dart';

typedef ExportLinkOpener = Future<bool> Function(Uri uri);

Future<bool> openExportLink(Uri uri) {
  return launchUrl(uri, mode: LaunchMode.externalApplication);
}

Uri? exportDownloadUri(String? value) {
  final uri = Uri.tryParse(value?.trim() ?? '');
  if (uri == null ||
      !uri.isAbsolute ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri;
}
