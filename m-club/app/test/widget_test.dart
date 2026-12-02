import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:m_club/catalog.dart';
import 'package:m_club/main.dart';

const coffee = Partner(
  id: 'forma',
  cityId: 'almaty',
  name: 'Forma Coffee',
  category: PartnerCategory.coffee,
  description: 'Кофе и выпечка',
  image: 'coffee.jpg',
  percent: 15,
  address: 'ул. Байтурсынова, 78',
  hours: '08:00–22:00',
  phone: '+7 (000) 000-00-01',
  terms: 'На заказ в зале',
  restrictions: 'Без других акций',
  minimum: 0,
  x: .43,
  y: .40,
);
const spa = Partner(
  id: 'line',
  cityId: 'almaty',
  name: 'Линия Spa',
  category: PartnerCategory.beauty,
  description: 'Уход и массаж',
  image: 'spa.jpg',
  percent: 20,
  address: 'ул. Тимирязева, 42',
  hours: '10:00–21:00',
  phone: '+7 (000) 000-00-02',
  terms: 'На процедуры по записи',
  restrictions: 'Без других акций',
  minimum: 5000,
  maximumDiscount: 2000,
  x: .34,
  y: .67,
);

class TestCatalog implements Catalog {
  final favorites = <String>{};
  Json config = const {};

  @override
  Future<CatalogData> load() async => CatalogData(
    [const City('almaty', 'Алматы'), const City('astana', 'Астана')],
    [coffee, spa],
    {...favorites},
    config,
  );

  @override
  Future<void> setFavorite(String id, bool favorite) async {
    if (favorite) {
      favorites.add(id);
    } else {
      favorites.remove(id);
    }
  }
}

void main() {
  testWidgets('возврат из карточки сохраняет фильтр, масштаб и сдвиг карты', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final catalog = TestCatalog();
    await tester.pumpWidget(MClubApp(catalog: catalog));
    await tester.pumpAndSettle();
    expect(find.text('Твои привилегии'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('club-tab-map')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('category-beauty')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Увеличить карту'));
    await tester.pumpAndSettle();
    final viewer = find.byKey(const ValueKey('partner-map'));
    final mapBounds = tester.getRect(viewer);
    final navigation = tester.getRect(
      find.byKey(const ValueKey('club-tab-map')),
    );
    expect(mapBounds.height, greaterThan(500));
    expect(navigation.top - mapBounds.bottom, inInclusiveRange(0, 12));
    expect(find.byType(ListView), findsNothing);
    final camera = tester
        .widget<InteractiveViewer>(viewer)
        .transformationController!;
    final before = camera.value.storage.toList();
    expect(camera.value.getMaxScaleOnAxis(), greaterThan(1));
    expect(camera.value.getTranslation().x, lessThan(0));
    expect(find.byKey(const ValueKey('pin-forma')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('pin-line')));
    await tester.pumpAndSettle();
    expect(find.text('Линия Spa'), findsOneWidget);
    await tester.tap(find.text('Отзывы'));
    await tester.pumpAndSettle();
    expect(find.text('Отзывов пока нет.'), findsOneWidget);
    await tester.tap(find.text('Товары и услуги'));
    await tester.pumpAndSettle();
    expect(
      find.text('Партнёр пока не добавил товары и услуги.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Информация'));
    await tester.pumpAndSettle();
    expect(find.text('Адрес: ул. Тимирязева, 42'), findsOneWidget);
    expect(find.text('На процедуры по записи'), findsOneWidget);
    expect(find.text('Максимальная скидка: 2 000 ₸'), findsOneWidget);
    final save = find.text('Сохранить в избранное');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(catalog.favorites, {'line'});

    await tester.tap(find.byTooltip('Назад к местам'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('category-beauty')))
          .selected,
      isTrue,
    );
    expect(
      tester
          .widget<InteractiveViewer>(viewer)
          .transformationController!
          .value
          .storage,
      before,
    );
    expect(find.byKey(const ValueKey('pin-forma')), findsNothing);
    expect(find.byKey(const ValueKey('pin-line')), findsOneWidget);

    await tester.tap(find.text('Список'));
    await tester.pumpAndSettle();
    expect(find.text('Линия Spa'), findsOneWidget);
    expect(find.text('Forma Coffee'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('category-coffee')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Показать карту'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('pin-forma')));
    await tester.pumpAndSettle();
    expect(find.text('Адрес: ул. Байтурсынова, 78'), findsOneWidget);
    expect(find.text('На заказ в зале'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.byKey(const ValueKey('category-coffee')))
          .selected,
      isTrue,
    );
    expect(camera.value.storage, before);
    await tester.tap(find.byKey(const ValueKey('club-tab-saved')));
    await tester.pumpAndSettle();
    expect(find.text('Линия Spa'), findsOneWidget);
  });

  testWidgets('город можно изменить вручную, пустая карта ведёт к списку', (
    tester,
  ) async {
    await tester.pumpWidget(MClubApp(catalog: TestCatalog()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Алматы'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Астана'));
    await tester.pumpAndSettle();
    expect(find.text('Карта партнёров'), findsOneWidget);
    await tester.tap(find.text('Перейти к списку'));
    await tester.pumpAndSettle();
    expect(find.text('Все места'), findsOneWidget);
  });
  testWidgets(
    'главная использует настройки сервера и обновляется без пересборки',
    (tester) async {
      final catalog = TestCatalog()
        ..config = {
          'homeTitle': 'Коммерческая главная',
          'announcement': 'Обновление каталога',
          'featuredOfferId': 'line',
          'showMembershipCard': false,
        };
      await tester.pumpWidget(MClubApp(catalog: catalog));
      await tester.pumpAndSettle();
      expect(find.text('Коммерческая главная'), findsOneWidget);
      expect(find.text('Обновление каталога'), findsOneWidget);
      expect(find.text('Линия Spa'), findsOneWidget);
      catalog.config = {
        'homeTitle': 'Новая главная',
        'defaultCityId': 'astana',
        'showMembershipCard': false,
      };
      await tester.drag(find.byType(ListView), const Offset(0, 380));
      await tester.pumpAndSettle();
      expect(find.text('Новая главная'), findsOneWidget);
      expect(find.text('Астана'), findsOneWidget);
      expect(find.text('В этом городе пока нет партнёров.'), findsOneWidget);
    },
  );
  testWidgets(
    'нижнее меню и категории помещаются в одну строку на узком экране',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MClubApp(catalog: TestCatalog()));
      await tester.pumpAndSettle();
      for (final (id, label) in [
        ('home', 'Главная'),
        ('map', 'Места'),
        ('qr', 'Сканер'),
        ('saved', 'Избранное'),
        ('profile', 'Профиль'),
      ]) {
        final item = find.byKey(ValueKey('club-tab-$id'));
        final bounds = tester.getRect(item);
        expect(bounds.height, greaterThanOrEqualTo(48));
        expect(bounds.width, greaterThanOrEqualTo(48));
        expect(bounds.left, greaterThanOrEqualTo(12));
        expect(bounds.right, lessThanOrEqualTo(308));
        expect(
          find.descendant(of: item, matching: find.text(label)),
          findsOneWidget,
        );
      }
      final chips = find.byType(ChoiceChip);
      expect(chips, findsNWidgets(4));
      expect({
        for (final chip in chips.evaluate())
          tester.getTopLeft(find.byWidget(chip.widget)).dy,
      }, hasLength(1));
      await tester.tap(find.byKey(const ValueKey('club-tab-profile')));
      await tester.pumpAndSettle();
      expect(find.text('Аккаунт и поддержка M Club.'), findsOneWidget);
    },
  );
}
