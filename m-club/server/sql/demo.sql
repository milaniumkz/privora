INSERT INTO cities VALUES ('almaty','Алматы'),('astana','Астана'),('shymkent','Шымкент'),('pavlodar','Павлодар')
ON CONFLICT DO NOTHING;
INSERT INTO organizations (id,name) VALUES ('forma','Forma Coffee'),('line','Линия Spa'),('drive','Drive Room')
ON CONFLICT DO NOTHING;
INSERT INTO branches (id,organization_id,city_id,name,address,hours,phone,x,y) VALUES
('forma-center','forma','almaty','Forma Coffee','ул. Байтурсынова, 78','Ежедневно, 08:00–22:00','+7 (000) 000-00-01',.43,.40),
('line-bostandyk','line','almaty','Линия Spa','ул. Тимирязева, 42','Вт–Вс, 10:00–21:00','+7 (000) 000-00-02',.34,.67),
('drive-medeu','drive','almaty','Drive Room','просп. Достык, 180','Ежедневно, 09:00–21:00','+7 (000) 000-00-03',.74,.52)
ON CONFLICT DO NOTHING;
INSERT INTO offers VALUES ('forma','forma-center'),('line','line-bostandyk'),('drive','drive-medeu') ON CONFLICT DO NOTHING;
INSERT INTO offer_versions (offer_id,category,description,terms,restrictions,image,percent,minimum,status)
SELECT d.*, 'published' FROM (VALUES
('forma','coffee','Кофе и выпечка','На заказ в зале','Не суммируется с другими акциями.','coffee.jpg',15,0),
('line','beauty','Уход и массаж','На выбранные процедуры по записи','Не суммируется с другими акциями.','spa.jpg',20,5000),
('drive','auto','Мойка и уход за авто','На стандартную мойку','Не суммируется с другими акциями.','auto.jpg',10,3000)
) AS d(offer_id,category,description,terms,restrictions,image,percent,minimum)
WHERE NOT EXISTS (SELECT 1 FROM offer_versions v WHERE v.offer_id = d.offer_id);
UPDATE branches SET latitude=43.2426, longitude=76.9290
WHERE id='forma-center' AND phone='+7 (000) 000-00-01' AND latitude IS NULL AND longitude IS NULL;
UPDATE branches SET latitude=43.2259, longitude=76.9175
WHERE id='line-bostandyk' AND phone='+7 (000) 000-00-02' AND latitude IS NULL AND longitude IS NULL;
UPDATE branches SET latitude=43.2306, longitude=76.9596
WHERE id='drive-medeu' AND phone='+7 (000) 000-00-03' AND latitude IS NULL AND longitude IS NULL;
