const login = document.querySelector('#login');
const office = document.querySelector('#office');
const status = document.querySelector('#status');
const branch = document.querySelector('#branch');
const actions = document.querySelector('#actions');
const results = document.querySelector('#results');
const result = document.querySelector('#result');
const logout = document.querySelector('#logout');
const roleNames = { admin: 'Администратор', owner: 'Владелец партнёра', cashier: 'Кассир' };
let token;
let challengeId;

async function api(path, method = 'GET', body) {
  const response = await fetch('/v1' + path, {
    method,
    headers: { ...(token && { Authorization: 'Bearer ' + token }), ...(body && { 'Content-Type': 'application/json' }) },
    body: body && JSON.stringify(body),
  });
  const data = response.status === 204 ? null : await response.json();
  if (!response.ok) throw Object.assign(new Error(data.error),{data});
  return data;
}

const field = (name, label, type = 'text', options, optional = false) => ({ name, label, type, options, optional });
const id = field('id', 'Идентификатор');
const reason = field('reason', 'Причина');
const active = field('active', 'Доступность', 'boolean', ['true','false']);
const current = () => '/partner/branches/' + encodeURIComponent(branch.value);
const url = value => encodeURIComponent(value);
const scoped = (title, method, path = '', fields = []) => ({ title, method, path: () => current() + path, fields, scoped:true });
const action = (title, method, path, ...fields) => ({ title, method, path: typeof path === 'function' ? path : () => path, fields });

const adminActions = [
  action('Реклама · сводный отчёт по сетям и пробному доступу','GET','/admin/ad-outcomes'),
  action('Реклама · импорт сверенного итога сети','PUT','/admin/ad-network-totals',
    field('day','Дата отчёта','date'),field('network','Сеть','text',['yandex','admob']),
    field('platform','ОС','text',['android','ios']),field('impressions','Показы','number'),
    field('clicks','Переходы','number'),field('revenueMinor','Доход в минимальных единицах','number'),
    field('currency','Валюта ISO'),reason),
  action('Библиотека креативов','GET','/admin/ad-creatives'),
  action('Отключить креатив','PATCH',d => '/admin/ad-creatives/' + url(d.id) + '/disable',id),

  action('Подтверждение страницы партнёра','PATCH',d => '/admin/brands/' + url(d.id) + '/verification',
    id,field('verified','Подтверждён','boolean',['true','false']),reason),
  action('Продвижение в ленте','GET','/admin/feed-promotions'),
  action('Модерация продвижения','PATCH',d => '/admin/feed-promotions/' + url(d.id) + '/moderate',
    id,field('approved','Одобрить','boolean',['true','false']),reason),
  action('Подтвердить внешнюю оплату рекламы','POST',d => '/admin/feed-promotions/' + url(d.id) + '/manual-payment',
    id,field('reference','Номер фактического платежа')),
  action('Район филиала','PUT',d => '/admin/branches/' + url(d.id) + '/district',id,field('district','Название района')),
  action('Жалобы на подтверждённые отзывы','GET','/admin/review-reports'),
  action('Решение по отзыву','PATCH',d => '/admin/verified-reviews/' + url(d.id),
    id,field('hide','Скрыть','boolean',['true','false']),reason),
  action('Жалобы из чатов','GET','/admin/chat-reports'),
  action('Гид недели · создать период','POST','/admin/guides',
    field('title','Название'),field('startsAt','Старт в ISO UTC'),field('endsAt','Окончание в ISO UTC'),
    field('targetPosts','Порог публикаций (3 или 11 для акции)','number'),field('minVisits','Минимум визитов','number'),
    field('engagement','Порог уникальных сохранений и планов','number'),field('winnersLimit','Лимит победителей','number')),
  action('Гид недели · очередь публикаций','GET','/admin/guides/entries'),
  action('Гид недели · решение модератора','PATCH',d => '/admin/guides/entries/' + url(d.id),
    id,field('approved','Одобрить','boolean',['true','false']),reason),
  action('Гид недели · подтвердить победителя','PUT',d => '/admin/guides/' + url(d.id) + '/winners/' + url(d.account),
    id,field('account','ID клиента'),reason),

  action('Базовая скидка без подписки','GET','/admin/discount-policy'),
  action('Изменить базовую скидку без подписки','PUT','/admin/discount-policy',
    field('basePercent','Базовая скидка, %','number'),reason),
  action('История изменений базовой скидки','GET','/admin/discount-policy/history'),
  action('Скидки филиалов и предупреждения','GET','/admin/branch-discounts'),
  action('Подарить месяц M Club','PUT',d => '/admin/membership-gifts/' + url(d.id),id,
    field('reference','Уникальный номер подарка'),reason),
  action('Отзывы магазина','GET','/admin/shop/reviews'),
  action('Скрыть или показать отзыв','PATCH',d => '/admin/shop/reviews/' + url(d.id),id,
    field('hidden','Скрыть','boolean',['true','false'])),
  action('Реклама · новая кампания','POST','/admin/ad-campaigns',field('branchId','Филиал'),field('title','Название')),
  action('Реклама · условия размещения','PATCH',d => '/admin/ad-campaigns/' + url(d.id) + '/placement',id,
    field('offerId','Оффер'),field('title','Новое название','text',undefined,true),field('fee','Цена размещения, ₸','number'),field('position','Порядок (0–100)','number'),
    field('start','Начало','date',undefined,true),field('end','Окончание (исключая дату)','date',undefined,true),reason),
  action('Kaspi · статус подключения','GET','/admin/kaspi'),
  action('Kaspi · получить SMS','POST','/admin/kaspi/start',field('phone','Номер кассира','tel')),
  action('Kaspi · подтвердить SMS','POST','/admin/kaspi/verify',field('code','Код из SMS','password')),
  action('Kaspi · выбрать организацию','PUT','/admin/kaspi/organization',id),
  action('Kaspi · проверить связь','POST','/admin/kaspi/check'),
  action('Kaspi · тарифы','GET','/admin/subscription/plans'),
  action('Kaspi · сохранить тариф','PUT',d => '/admin/subscription/plans/' + url(d.months),
    field('months','Месяцев','text',['1','6','12']),field('amount','Цена, ₸','number'),active,reason),
  action('Kaspi · платежи','GET','/admin/subscription/payments'),
  action('История настроек приложения','GET','/admin/app-config/history'),
  action('Восстановить настройки','POST','/admin/app-config/restore',
    field('revision','Текущая версия','number'),field('target','Версия для восстановления','number'),reason),
  action('Статус WhatsApp Business','GET','/admin/whatsapp'),
  action('Подключить WhatsApp Business','PUT','/admin/whatsapp',
    field('phoneNumberId','Phone Number ID'),field('templateName','Шаблон авторизации'),
    field('language','Язык шаблона'),field('accessToken','Токен Meta','password'),reason),
  action('Отключить WhatsApp Business','DELETE','/admin/whatsapp',reason),
  action('Партнёры', 'GET', '/admin/partners'),
  action('Создать партнёра', 'POST', '/admin/partners', id, field('name','Название')),
  action('Изменить доступность партнёра','PATCH',d => '/admin/partners/' + url(d.id), id, active, reason),
  action('Города','GET','/cities'),
  action('Создать или переименовать город','PUT',d => '/admin/cities/' + url(d.id),id,field('name','Название'),reason),
  action('Изменить данные филиала','PATCH',d => '/admin/branches/' + url(d.id) + '/details',id,
    field('cityId','Идентификатор города'),field('name','Название'),field('address','Адрес'),
    field('hours','Часы работы'),field('phone','Телефон'),
    field('x','X на схеме (0–1)','decimal'),field('y','Y на схеме (0–1)','decimal'),field('latitude','Широта GPS','coordinate',undefined,true),field('longitude','Долгота GPS','coordinate',undefined,true),reason),
  action('Создать филиал', 'POST', '/admin/branches', id, field('organizationId','Идентификатор партнёра'),
    field('cityId','Идентификатор города'), field('name','Название'),
    field('address','Адрес'),field('hours','Часы работы'),field('phone','Телефон'),
    field('x','X на схеме (0–1)','decimal'),field('y','Y на схеме (0–1)','decimal'),field('latitude','Широта GPS','coordinate',undefined,true),field('longitude','Долгота GPS','coordinate',undefined,true)),
  action('Изменить доступность филиала','PATCH',d => '/admin/branches/' + url(d.id), id, active, reason),
  action('Версии на модерации','GET','/admin/offer-versions'),
  action('Модерация оффера','POST',d => '/admin/offer-versions/' + url(d.id) + '/moderate',id,
    field('status','Решение','text',['published','draft','paused']),reason),
  action('Заявки на продвижение','GET','/admin/campaigns'),
  action('Решение по заявке','PATCH',d => '/admin/campaigns/' + url(d.id),id,
    field('status','Статус','text',['approved','rejected','active','paused','closed']),reason),
  action('Обращения','GET','/admin/support'),
  action('Закрыть обращение','PATCH',d => '/admin/support/' + url(d.id) + '/close',id),
  action('Аудит','GET','/admin/audit'),
  action('Выдать тестовое право','PUT',d => '/admin/demo-entitlements/' + url(d.id),id,field('days','Дней','number'),reason),
];

function managementActions(role, commercial) {
  const createOffer = action('Создать версию оффера','POST',d => current() + '/offers/' + url(d.id) + '/versions',
    id,field('category','Категория','text',['coffee','beauty','auto']),field('description','Описание'),
    field('terms','Условия'),field('restrictions','Ограничения'),
    field('image','Фото','text',['coffee.jpg','spa.jpg','auto.jpg']),field('percent','Скидка, %','number'),field('minimum','Минимальный чек, ₸','number'),
    field('maximumDiscount','Максимальная скидка, ₸','number',undefined,true),
    field('startsAt','Начало периода (с часовым поясом)','text',undefined,true),
    field('endsAt','Конец периода (с часовым поясом)','text',undefined,true),
    field('totalLimit','Лимит для всех клиентов','number',undefined,true),
    field('clientLimit','Лимит на клиента','number',undefined,true));
  return [
    scoped('Скидки филиала','GET','/discount'),
    {...scoped('Скидка по подписке','PUT','/discount',[
      field('clubPercent','Максимальная скидка VIP с подпиской, % (пусто — базовая)','number',undefined,true),
    ]), transform:values => ({clubPercent:values.clubPercent ?? null})},
    scoped('Товары и услуги филиала','GET','/shop/items'),
    scoped('Добавить товар или услугу','POST','/shop/items',[
      field('title','Название'),field('description','Описание'),
      field('kind','Тип','text',['product','service']),field('price','Цена, ₸','number'),
      field('bookingMinutes','Длительность брони, минуты','number',undefined,true),active,
    ]),
    action('Заказы магазина','GET','/partner/shop/orders'),
    scoped('Офферы филиала','GET','/offers'),
    {...createOffer,scoped:true},
    action('Отправить на модерацию','POST',d => '/partner/offer-versions/' + url(d.id) + '/submit',id),
    scoped('Сотрудники','GET','/staff'),
    scoped('Добавить сотрудника','POST','/staff',[
      field('email','Электронная почта','email'),field('password','Начальный пароль','password'),
      field('role','Роль','text',role === 'admin' ? ['owner','cashier'] : ['cashier']),reason,
    ]),
    {...action('Отозвать доступ','DELETE',d => current() + '/staff/' + url(d.id),id,reason),scoped:true},
    scoped('Отчёт','GET','/reports'),
    action('Реклама · оплатить размещение','POST',d => '/partner/campaigns/' + url(d.id) + '/payment',id),
    action('Реклама · отчёт','GET',d => '/ad-campaigns/' + url(d.id) + '/report?' + new URLSearchParams(
      Object.fromEntries(Object.entries({start:d.start,end:d.end}).filter(([,value]) => value))),id,
      field('start','Начало','date',undefined,true),field('end','Окончание (исключая дату)','date',undefined,true)),
    scoped('Заявки филиала','GET','/campaigns'),
    scoped('Подать заявку','POST','/campaigns',[field('title','Название')]),
    action('Сторно чека','POST',d => '/partner/' + (commercial ? 'qr-challenges' : 'demo-challenges') + '/' + url(d.id) + '/reverse',id,reason),
  ];
}

const cashierActions = (commercial) => {
  const endpoint = commercial ? 'qr-challenges' : 'demo-challenges';
  return [
  scoped('Опубликованные офферы','GET','/offers'),
  scoped('Чеки','GET','/' + endpoint),
  scoped(commercial ? 'Создать QR' : 'Создать тестовый чек','POST','/' + endpoint,[
    field('offerId',commercial ? 'Оффер (необязательно)' : 'Идентификатор оффера','text',undefined,commercial),field('receipt','Номер чека'),field('amount','Сумма, ₸','number'),
  ]),
  ...commercial ? [] : [action('Подтвердить чек','POST',d => '/partner/' + endpoint + '/' + url(d.id) + '/confirm',id)],
  action('Отменить чек','POST',d => '/partner/' + endpoint + '/' + url(d.id) + '/cancel',id),
];
};

function showStatus(message, error = false) {
  status.textContent = message;
  status.toggleAttribute('data-error',error);
}

function showResult(title, data) {
  document.querySelector('#result-title').textContent = title;
  results.hidden = false;
  result.replaceChildren();
  const rows = data === null ? [] : Array.isArray(data) ? data : [data];
  if (!rows.length) {
    result.textContent = data === null ? 'Операция выполнена.' : 'Записей пока нет.';
    return;
  }
  const columns = [...new Set(rows.flatMap(Object.keys))];
  const table = document.createElement('table');
  const head = table.createTHead().insertRow();
  for (const column of columns) {
    const label = document.createElement('th');
    label.scope = 'col';
    label.textContent = column;
    head.append(label);
  }
  const body = table.createTBody();
  for (const row of rows) {
    const entry = body.insertRow();
    for (const column of columns) {
      const cell = entry.insertCell();
      if (column === 'qrImage' && /^data:image\/png;base64,[A-Za-z0-9+/=]+$/.test(row[column])) {
        const image = document.createElement('img');
        image.alt = 'QR-код чека';
        image.width = image.height = 240;
        image.src = row[column];
        cell.append(image);
      } else if (column === 'paymentUrl' && /^https:\/\/pay\.kaspi\.kz\//.test(row[column])) {
        const link = document.createElement('a');
        link.href = row[column];
        link.target = '_blank';
        link.rel = 'noopener noreferrer';
        link.textContent = 'Открыть Kaspi';
        cell.append(link);
      } else if (column === 'warning') {
        cell.textContent = row[column] ? 'Клубная скидка не выше базовой' : '—';
      } else {
        cell.textContent = row[column] == null ? '—'
          : typeof row[column] === 'object' ? JSON.stringify(row[column]) : row[column];
      }
    }
  }
  result.append(table);
}

function createForm(definition) {
  const form = document.createElement('form');
  const heading = document.createElement('h2');
  heading.textContent = definition.title;
  form.append(heading);
  for (const spec of definition.fields) {
    const label = document.createElement('label');
    label.textContent = spec.label;
    const input = document.createElement(spec.options ? 'select' : 'input');
    input.name = spec.name;
    input.setAttribute('aria-label', spec.label);
    input.required = !spec.optional;
    if (spec.options) {
      for (const value of spec.options) input.add(new Option(value,value));
    } else {
      input.type = ['decimal','coordinate'].includes(spec.type) ? 'number' : spec.type;
      if (spec.type === 'coordinate') input.step = 'any';
      if (spec.type === 'decimal') { input.step = 'any'; input.min = 0; input.max = 1; }
      if (spec.type === 'password') {
        if (spec.name === 'code') {
          input.pattern = '[0-9]{4,8}';
          input.inputMode = 'numeric';
          input.autocomplete = 'one-time-code';
        } else {
          input.minLength = 12;
          input.autocomplete = 'new-password';
        }
      }
    }
    label.append(input);
    form.append(label);
  }
  const button = document.createElement('button');
  button.disabled = Boolean(definition.scoped && !branch.value);
  button.textContent = definition.method === 'GET' ? 'Показать' : 'Выполнить';
  form.append(button);
  form.onsubmit = async event => {
    event.preventDefault();
    button.disabled = true;
    showStatus('Выполняется…');
    try {
      const values = Object.fromEntries(new FormData(form));
      for (const spec of definition.fields) {
        if (spec.optional && values[spec.name] === '') {
          delete values[spec.name];
          continue;
        }
        if (['number','decimal','coordinate'].includes(spec.type)) values[spec.name] = Number(values[spec.name]);
        if (spec.type === 'boolean') values[spec.name] = values[spec.name] === 'true';
      }
      const body = definition.method === 'GET' ? undefined : definition.transform ? definition.transform(values) : values;
      showResult(definition.title,await api(definition.path(values),definition.method,body));
      for (const input of form.querySelectorAll('input[type=password]')) input.value = '';
      showStatus('Готово.');
    } catch (error) {
      showStatus('Операция не выполнена. Код: ' + error.message,true);
    } finally {
      button.disabled = false;
    }
  };
  return form;
}

function adFileForm(report = false) {
  const form = createForm(action(report ? 'Реклама · выгрузить CSV' : 'Реклама · загрузить баннер',
    'PUT','',id,...(report ? [field('start','Начало','date',undefined,true),
      field('end','Окончание (исключая дату)','date',undefined,true)] : [field('image','Изображение до 2 МБ','file')])));
  if (!report) form.elements.image.accept = 'image/png,image/jpeg,image/webp';
  form.onsubmit = async event => {
    event.preventDefault();
    const button = form.querySelector('button');
    const values = new FormData(form);
    button.disabled = true;
    try {
      if (report) {
        const params = new URLSearchParams({format:'csv'});
        for (const key of ['start','end']) if (values.get(key)) params.set(key,values.get(key));
        const response = await fetch('/v1/ad-campaigns/' + url(values.get('id')) + '/report?' + params,
          {headers:{Authorization:'Bearer ' + token}});
        if (!response.ok) throw new Error((await response.json()).error);
        const location = URL.createObjectURL(await response.blob());
        const link = document.createElement('a');
        link.href = location;
        link.download = 'campaign-report.csv';
        link.click();
        setTimeout(() => URL.revokeObjectURL(location),1000);
      } else {
        const image = values.get('image');
        if (image.size > 2*1024*1024) throw new Error('Изображение превышает 2 МБ');
        const response = await fetch('/v1/admin/ad-campaigns/' + url(values.get('id')) + '/banner',{
          method:'PUT',headers:{Authorization:'Bearer ' + token,'Content-Type':image.type},body:image,
        });
        if (!response.ok) throw new Error((await response.json()).error);
        form.elements.image.value = '';
      }
      showStatus('Готово.');
    } catch (error) {
      showStatus('Операция не выполнена. ' + error.message,true);
    } finally {
      button.disabled = false;
    }
  };
  return form;
}

async function settingsForm() {
  const config = await api('/app-config');
  const fields = [
    field('homeTitle','Заголовок главной'),field('homeSubtitle','Подзаголовок главной'),
    field('announcement','Объявление','text',undefined,true),
    field('defaultCityId','Город по умолчанию','text',undefined,true),
    field('featuredOfferId','Оффер на главной','text',undefined,true),
    field('showMembershipCard','Показать карточку-пример','boolean',['true','false']),
    field('checkoutEnabled','Принимать новые чеки','boolean',['true','false']),reason,
  ];
  const form = createForm(action('Настройки приложения','PATCH','/admin/app-config',...fields));
  for (const [key,value] of Object.entries(config)) {
    if (form.elements[key]) form.elements[key].value = value ?? '';
  }
  form.onsubmit = async event => {
    event.preventDefault();
    const button = form.querySelector('button');
    button.disabled = true;
    try {
      const values = Object.fromEntries(new FormData(form));
      const patch = {
        homeTitle:values.homeTitle,homeSubtitle:values.homeSubtitle,announcement:values.announcement,
        defaultCityId:values.defaultCityId.trim() || null,featuredOfferId:values.featuredOfferId.trim() || null,
        showMembershipCard:values.showMembershipCard === 'true',checkoutEnabled:values.checkoutEnabled === 'true',
      };
      const updated = await api('/admin/app-config','PATCH',{revision:config.revision,reason:values.reason,patch});
      config.revision = updated.revision;
      showStatus('Настройки сохранены. Версия ' + updated.revision + '.');
    } catch (error) {
      showStatus(error.message === 'settings_changed' ? 'Настройки уже изменились. Заново откройте кабинет.' : 'Изменение не сохранено. Код: ' + error.message,true);
    } finally {
      button.disabled = false;
    }
  };
  return form;
}

async function adDeliveryForm() {
  const config=await api('/admin/ad-delivery');
  const flags={external:'Сетевые объявления',rewarded:'Пробные 24 часа',yandex:'Баннеры Яндекса',
    admob:'AdMob',footer:'Нижние блоки',hero:'Баннеры на главной',feed:'Нативный блок в ленте',
    own:'Собственные креативы',upsell:'Предложения подписки'};
  const formats=['footer','hero','feed','reward'];
  const platforms=['android','ios','yandexAndroid','yandexIos'];
  const formatsFor=os=>os.startsWith('yandex')?['footer','hero']:formats;
  const specs=[
    ...Object.entries(flags).map(([key,label])=>field(key,label,'boolean',['false','true'])),
    field('viewsRequired','Просмотров на активацию','number'),
    field('holdbackPercent','Контрольная группа, %','number'),
    field('upsellCooldownHours','Пауза после скрытия предложения, часы','number'),
    ...platforms.flatMap(os=>formatsFor(os).map(format=>field(os+'_'+format,os+' · '+format,'text',undefined,true))),
    reason,
  ];
  const form=createForm(action('Реклама · сети, места и награды','PUT','/admin/ad-delivery',...specs));
  const info=document.createElement('p');
  info.textContent=config.live?'Серверный разрешитель показов включён.':'Серверный разрешитель выключен. Изменение настроек не включает реальные показы.';
  form.prepend(info);
  for(const key of [...Object.keys(flags),'viewsRequired','holdbackPercent','upsellCooldownHours'])form.elements[key].value=config[key];
  for(const os of platforms)for(const format of formatsFor(os))form.elements[os+'_'+format].value=config[os]?.[format] ?? '';
  form.onsubmit=async event=>{
    event.preventDefault();
    const values=Object.fromEntries(new FormData(form));
    const patch={};
    for(const key of Object.keys(flags))patch[key]=values[key]==='true';
    for(const key of ['viewsRequired','holdbackPercent','upsellCooldownHours'])patch[key]=Number(values[key]);
    for(const os of platforms)patch[os]=Object.fromEntries(formatsFor(os).map(format=>[format,values[os+'_'+format].trim() || null]));
    const button=form.querySelector('button');
    button.disabled=true;
    try{await api('/admin/ad-delivery','PUT',{patch,reason:values.reason});showStatus('Рекламные настройки сохранены.');}
    catch(error){showStatus('Настройки не сохранены. '+error.message,true);}
    finally{button.disabled=false;}
  };
  return form;
}

function creativeForm(){
  const form=createForm(action('Загрузить или заменить креатив','POST','/admin/ad-creatives',
    field('id','ID для замены (пусто для нового)','text',undefined,true),
    field('brandId','Бренд'),field('branchId','Филиал'),
    field('bookingItemId','Услуга для брони','text',undefined,true),
    field('body','Текст'),field('surface','Место','text',['library','hero','footer','feed']),
    field('active','Опубликовать','boolean',['false','true']),field('file','Фото или видео','file')));
  const info=document.createElement('p');
  info.textContent='PNG, JPEG и WebP до 2 МБ. Видео MP4 H.264 до 12 МБ и 30 секунд. Для черновиков выберите library.';
  form.prepend(info);
  const media=document.createElement('div');
  form.append(media);
  form.elements.file.accept='image/png,image/jpeg,image/webp,video/mp4';
  form.elements.file.required=false;
  let preview;
  form.elements.file.onchange=()=>{
    if(preview)URL.revokeObjectURL(preview);
    media.replaceChildren();
    const file=form.elements.file.files[0];
    if(!file)return;
    preview=URL.createObjectURL(file);
    const item=document.createElement(file.type==='video/mp4'?'video':'img');
    item.src=preview;item.alt='Предпросмотр';item.width=240;
    if(item instanceof HTMLVideoElement){item.controls=true;item.muted=true;}
    media.append(item);
  };
  form.onsubmit=async event=>{
    event.preventDefault();
    const button=form.querySelector('button');
    const values=Object.fromEntries(new FormData(form));
    const file=values.file;
    button.disabled=true;
    try{
      let ids=[];
      if(file?.size){
        const isVideo=file.type==='video/mp4';
        if(file.size>(isVideo?12:2)*1024*1024)throw Error('Слишком большой файл');
        const uploaded=await fetch('/v1/partner/brands/'+url(values.brandId)+'/media?purpose=advertising',{
          method:'POST',headers:{Authorization:'Bearer '+token,'Content-Type':file.type},body:file,
        });
        const payload=await uploaded.json();
        if(!uploaded.ok)throw Error(payload.error);
        ids=[payload.id];
      }else if(values.id){
        const old=(await api('/admin/ad-creatives')).find(row=>row.id===values.id);
        ids=(old?.media??[]).map(row=>row.id);
      }
      const body={brandId:values.brandId,branchId:values.branchId,body:values.body,surface:values.surface,
        bookingItemId:values.bookingItemId||null,active:values.active==='true',media:ids};
      const path='/admin/ad-creatives'+(values.id?'/'+url(values.id):'');
      showResult('Креатив',await api(path,values.id?'PUT':'POST',body));
      showStatus('Креатив сохранён.');
    }catch(error){showStatus('Креатив не сохранён. '+error.message,true);}
    finally{button.disabled=false;}
  };
  return form;
}

function cashierQuoteForm() {
  const definition = action('Подтвердить чек','GET','',id);
  const form = createForm(definition);
  const load = form.querySelector('button');
  load.textContent = 'Проверить сумму';
  const amounts = document.createElement('p');
  amounts.setAttribute('aria-live','polite');
  const confirm = document.createElement('button');
  confirm.type = 'button';
  confirm.textContent = 'Подтвердить сумму';
  confirm.disabled = true;
  form.append(amounts,confirm);
  let quote;
  const reset = () => {
    quote = null;
    confirm.disabled = true;
    amounts.textContent = '';
  };
  const showQuote = row => {
    quote = row.status === 'reserved' ? row : null;
    confirm.disabled = !quote;
    const money = value => new Intl.NumberFormat('ru-KZ').format(value) + ' ₸';
    amounts.textContent = 'До скидки: ' + money(row.amount) + ' · Скидка: ' + money(row.discount) +
      (row.percent == null ? '' : ' (' + new Intl.NumberFormat('ru-KZ').format(row.percent) + '%)') + ' · К оплате: ' + money(row.total) +
      (row.status === 'confirmed' ? ' · Подтверждено' : '');
  };
  const endpoint = value => '/partner/qr-challenges/' + url(value);
  form.elements.id.addEventListener('input',reset);
  form.onsubmit = async event => {
    event.preventDefault();
    reset();
    load.disabled = true;
    const receipt = form.elements.id.value.trim();
    try {
      const row = await api(endpoint(receipt) + '/quote');
      if (receipt === form.elements.id.value.trim()) showQuote(row);
      showStatus('Проверьте расчёт.');
    } catch (error) {
      showStatus(error.message === 'receipt_not_reserved'
        ? 'Нужно дождаться сканирования QR клиентом.' : 'Чек недоступен. ' + error.message,true);
    } finally {
      load.disabled = false;
    }
  };
  confirm.onclick = async () => {
    if (!quote) return;
    const currentQuote = quote;
    confirm.disabled = load.disabled = form.elements.id.disabled = true;
    try {
      const row = await api(endpoint(currentQuote.id) + '/confirm','POST',{quoteToken:currentQuote.quoteToken});
      showQuote(row);
      showStatus('Чек подтверждён.');
    } catch (error) {
      if (error.data?.quote) {
        showQuote(error.data.quote);
        showStatus('Скидка изменилась. Проверьте новую сумму и подтвердите её заново.',true);
      } else {
        reset();
        showStatus('Чек не подтверждён. ' + error.message,true);
      }
    } finally {
      load.disabled = form.elements.id.disabled = false;
    }
  };
  return form;
}

async function openOffice(role) {
  const branches = await api('/partner/branches');
  branch.replaceChildren(...branches.map(row => new Option(row.name + ' · ' + row.id,row.id)));
  const {commercialQr,demoRedemptions} = await api('/capabilities');
  const definitions = role === 'cashier' ? cashierActions(commercialQr)
    : [...(role === 'admin' ? adminActions.filter(action => demoRedemptions || action.title !== 'Выдать тестовое право') : []), ...managementActions(role, commercialQr)];
  const forms = definitions.map(createForm);
  if (role === 'cashier' && commercialQr) forms.splice(3,0,cashierQuoteForm());
  if (role !== 'cashier') forms.push(adFileForm(true));
  if (role === 'admin') forms.unshift(await settingsForm(),await adDeliveryForm(),creativeForm(),adFileForm());
  actions.replaceChildren(...forms);
  document.querySelector('#role').textContent = roleNames[role];
  login.reset();
  login.hidden = true;
  office.hidden = logout.hidden = false;
}

login.onsubmit = async event => {
  event.preventDefault();
  const button = login.querySelector('button');
  button.disabled = true;
  try {
    const data = Object.fromEntries(new FormData(login));
    const session = challengeId
      ? await api('/auth/email/verify','POST',{challengeId,code:data.code})
      : await api('/auth/login','POST',{email:data.email,password:data.password});
    if (session.verificationRequired) {
      challengeId = session.challengeId;
      for (const name of ['email','password']) {
        const input = login.elements[name];
        input.disabled = input.closest('label').hidden = true;
      }
      login.elements.password.value = '';
      login.elements.code.required = true;
      login.elements.code.closest('label').hidden = false;
      login.elements.code.focus();
      button.textContent = 'Подтвердить';
      showStatus('Введите код из письма.');
      return;
    }
    challengeId = undefined;
    for (const name of ['email','password']) {
      const input = login.elements[name];
      input.disabled = input.closest('label').hidden = false;
    }
    login.elements.code.required = false;
    login.elements.code.closest('label').hidden = true;
    button.textContent = 'Войти';
    token = session.token;
    if (!Object.hasOwn(roleNames,session.role)) {
      await api('/auth/logout','POST');
      throw new Error('role_not_supported');
    }
    await openOffice(session.role);
    showStatus('');
  } catch (error) {
    token = undefined;
    showStatus('Вход не выполнен. Код: ' + error.message,true);
  } finally {
    button.disabled = false;
  }
};

logout.onclick = async () => {
  try { await api('/auth/logout','POST'); } catch { /* Local sign-out still completes. */ }
  token = undefined;
  result.replaceChildren();
  actions.replaceChildren();
  office.hidden = logout.hidden = results.hidden = true;
  login.hidden = false;
  showStatus('');
};
