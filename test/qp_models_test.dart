import 'package:dongwen/models/qp_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('QpModels parsing & helpers', () {
    test('resolvePortalAssetUrl handles relative & absolute URLs', () {
      expect(
        resolvePortalAssetUrl('/api/qp/img?url=abc', 'https://www.dongwen.cc/'),
        'https://www.dongwen.cc/api/qp/img?url=abc',
      );
      expect(
        resolvePortalAssetUrl('https://img.example.com/a.jpg', 'https://www.dongwen.cc'),
        'https://img.example.com/a.jpg',
      );
      expect(resolvePortalAssetUrl('', 'https://www.dongwen.cc'), isNull);
    });

    test('QpMediaCard parses douban/tmdb card and request status', () {
      final card = QpMediaCard.fromJson({
        'media_type': 'tv',
        'tmdb_id': 94997,
        'douban_id': '34865529',
        'title': '龙之家族',
        'year': 2022,
        'poster': '/api/qp/img?url=poster1',
        'douban_rating': 8.8,
        'in_library': false,
        'vote_count': 5,
        'request_status': 'downloading',
      }, 'https://www.dongwen.cc');

      expect(card.isTv, isTrue);
      expect(card.tmdbId, 94997);
      expect(card.poster, 'https://www.dongwen.cc/api/qp/img?url=poster1');
      expect(card.displayRating, 8.8);
      expect(card.voteCount, 5);
      expect(card.requestStatus, 'downloading');
    });

    test('QpTorrentItem parses resolution, free promo, remux and tags', () {
      final item = QpTorrentItem.fromJson({
        'rid': 'site1:123',
        'title': 'Dune.Part.Two.2024.2160p.UHD.BluRay.REMUX.DV.HDR.TrueHD',
        'subtitle': '沙丘2 原盘 杜比视界',
        'site_name': 'MTeam',
        'size_bytes': 85899345920,
        'seeders': 42,
        'score': 96.4,
        'promo': '2xfree',
        'hr': false,
        'rule_ok': true,
        'parsed': {
          'resolution': '2160p',
          'hdr': 'DV',
          'source': 'REMUX',
          'codec': 'HEVC',
        },
      });

      expect(item.resolutionBucket, '2160p');
      expect(item.isFree, isTrue);
      expect(item.isRemux, isTrue);
      expect(item.displayTags, containsAll(['2160p', 'DV', 'REMUX', 'HEVC']));
      expect(formatQpBytes(item.sizeBytes), '80.0 GB');
    });

    test('QpDownloadTask normalizes progress and Chinese state labels', () {
      final task = QpDownloadTask.fromJson({
        'hash': 'abc',
        'name': 'F1.2025.2160p.REMUX.mkv',
        'state': 'downloading',
        'progress': 0.634,
        'size': 64424509440,
        'dlspeed': 15728640,
        'category': 'REMUX电影',
        'request': {'id': 7, 'title': 'F1：狂飙飞车', 'status': 'downloading'},
      });

      expect(task.normalizedProgress, closeTo(0.634, 0.001));
      expect(task.stateLabel, '下载中');
      expect(task.requestTitle, 'F1：狂飙飞车');
      expect(formatQpSpeed(task.dlSpeed), '15.0 MB/s');
    });

    test('QpStatusLabel renders downloading percentage and following state', () {
      expect(qpStatusLabel('downloading', progress: 48.6), '下载中 49%');
      expect(qpStatusLabel('done', following: true), '追更中');
      expect(qpStatusLabel('pending'), '待处理');
    });
  });
}
