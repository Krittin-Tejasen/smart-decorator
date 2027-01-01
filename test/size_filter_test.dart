import 'package:flutter_test/flutter_test.dart';
import 'package:smart_decorator/core/services/product_match_service.dart';
import 'package:smart_decorator/shared/models/furniture_item.dart';

FurnitureItem itemSized(String? source) => FurnitureItem.fromJson({
      'id': '1',
      'label': 'desk',
      'dimensions_m': {'width_m': 1.1, 'depth_m': 3.4, 'height_m': 0.76, 'source': source},
    });

void main() {
  test('sends a LiDAR size in centimetres', () {
    expect(BackendProductMatchService.sizeFields(itemSized('lidar+model')), {
      'size_width_cm': '110.0',
      'size_depth_cm': '340.0',
      'size_height_cm': '76.0',
    });
  });

  test('sends nothing for a monocular or unlabelled size, or with the filter off', () {
    expect(BackendProductMatchService.sizeFields(itemSized('monocular')), isEmpty);
    expect(BackendProductMatchService.sizeFields(itemSized(null)), isEmpty);
    expect(
      BackendProductMatchService.sizeFields(itemSized('lidar'), filter: const MatchFilter(size: false)),
      isEmpty,
    );
  });
}
