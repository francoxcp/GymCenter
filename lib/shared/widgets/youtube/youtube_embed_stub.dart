import 'package:flutter/material.dart';

/// En Android/iOS nativos (no prioritarios) no se incrusta el reproductor.
Widget buildYouTubeEmbed(String videoId) => const Center(
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          'El video se ve en la versión web de la app.',
          textAlign: TextAlign.center,
        ),
      ),
    );
