import 'package:flutter/material.dart';

/// Circular avatar with a placeholder when there is no URL. [onLoadError]
/// fires when the (pre-signed, expiring) URL fails to load so callers can
/// re-fetch the profile for a fresh one.
class UserAvatar extends StatelessWidget {
  const UserAvatar({
    super.key,
    required this.url,
    this.radius = 20,
    this.onLoadError,
  });

  final String url;
  final double radius;
  final VoidCallback? onLoadError;

  @override
  Widget build(BuildContext context) {
    final hasImage = url.isNotEmpty;
    return Semantics(
      label: hasImage ? '用户头像' : '默认头像',
      image: true,
      excludeSemantics: true,
      child: CircleAvatar(
        radius: radius,
        backgroundImage: hasImage ? NetworkImage(url) : null,
        onBackgroundImageError: hasImage && onLoadError != null
            ? (_, _) => onLoadError!()
            : null,
        child: hasImage ? null : Icon(Icons.person, size: radius),
      ),
    );
  }
}
