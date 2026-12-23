import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/widgets.dart';

import 'youtube.dart' show youTubeEmbedUrl;

@JS('document.createElement')
external _Iframe _createElement(String tag);

extension type _Iframe._(JSObject _) implements JSObject {
  external set src(String value);
  external set allow(String value);
  external set allowFullscreen(bool value);
  external set title(String value);
  external set referrerPolicy(String value);
  external _Style get style;
}

extension type _Style._(JSObject _) implements JSObject {
  external set border(String value);
  external set width(String value);
  external set height(String value);
}

final _registered = <String>{};

/// Reproductor oficial de YouTube (sin cookies) dentro de la app.
Widget buildYouTubeEmbed(String videoId) {
  final viewType = 'gymlab-youtube-$videoId';
  if (_registered.add(viewType)) {
    ui_web.platformViewRegistry.registerViewFactory(viewType, (int _) {
      final iframe = _createElement('iframe')
        ..src = youTubeEmbedUrl(videoId)
        ..title = 'Video de técnica'
        ..allow = 'autoplay; encrypted-media; picture-in-picture; fullscreen'
        ..allowFullscreen = true
        ..referrerPolicy = 'strict-origin-when-cross-origin';
      iframe.style
        ..border = '0'
        ..width = '100%'
        ..height = '100%';
      return iframe;
    });
  }
  return HtmlElementView(viewType: viewType);
}
