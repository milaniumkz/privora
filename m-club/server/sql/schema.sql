CREATE TABLE IF NOT EXISTS cities (
  id text PRIMARY KEY, name text NOT NULL UNIQUE
);
CREATE TABLE IF NOT EXISTS organizations (
  id text PRIMARY KEY, name text NOT NULL, active boolean NOT NULL DEFAULT true
);
CREATE TABLE IF NOT EXISTS branches (
  id text PRIMARY KEY, organization_id text NOT NULL REFERENCES organizations,
  city_id text NOT NULL REFERENCES cities, name text NOT NULL,
  address text NOT NULL, hours text NOT NULL, phone text NOT NULL,
  x numeric NOT NULL CHECK (x BETWEEN 0 AND 1),
  y numeric NOT NULL CHECK (y BETWEEN 0 AND 1),
  active boolean NOT NULL DEFAULT true
);
CREATE TABLE IF NOT EXISTS accounts (
  id uuid PRIMARY KEY, email text UNIQUE, password_hash text,
  role text NOT NULL CHECK (role IN ('guest','client','owner','cashier','admin')),
  active boolean NOT NULL DEFAULT true,
  CHECK ((email IS NULL AND password_hash IS NULL) = (role = 'guest'))
);
CREATE TABLE IF NOT EXISTS memberships (
  account_id uuid REFERENCES accounts ON DELETE CASCADE,
  branch_id text REFERENCES branches, PRIMARY KEY (account_id, branch_id)
);
CREATE TABLE IF NOT EXISTS sessions (
  token_hash text PRIMARY KEY, account_id uuid NOT NULL REFERENCES accounts ON DELETE CASCADE,
  expires_at timestamptz NOT NULL DEFAULT now() + interval '30 days'
);
CREATE TABLE IF NOT EXISTS offers (
  id text PRIMARY KEY, branch_id text NOT NULL REFERENCES branches
);
CREATE TABLE IF NOT EXISTS offer_versions (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, offer_id text NOT NULL REFERENCES offers,
  category text NOT NULL CHECK (category IN ('coffee','beauty','auto')),
  description text NOT NULL, terms text NOT NULL, restrictions text NOT NULL, image text NOT NULL,
  percent integer NOT NULL CHECK (percent BETWEEN 1 AND 100),
  minimum integer NOT NULL CHECK (minimum >= 0),
  maximum_discount integer CHECK (maximum_discount > 0),
  status text NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','review','published','paused')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS one_published_offer ON offer_versions (offer_id) WHERE status = 'published';
CREATE TABLE IF NOT EXISTS favorites (
  account_id uuid REFERENCES accounts ON DELETE CASCADE,
  offer_id text REFERENCES offers, PRIMARY KEY (account_id, offer_id)
);
CREATE TABLE IF NOT EXISTS entitlements (
  account_id uuid PRIMARY KEY REFERENCES accounts ON DELETE CASCADE,
  expires_at timestamptz NOT NULL
);
CREATE TABLE IF NOT EXISTS challenges (
  id uuid PRIMARY KEY, code_hash text NOT NULL UNIQUE,
  branch_id text NOT NULL REFERENCES branches, version_id bigint NOT NULL REFERENCES offer_versions,
  cashier_id uuid NOT NULL REFERENCES accounts, client_id uuid REFERENCES accounts,
  receipt text NOT NULL, amount integer NOT NULL CHECK (amount > 0),
  discount integer NOT NULL CHECK (discount BETWEEN 0 AND amount),
  status text NOT NULL DEFAULT 'issued' CHECK (status IN ('issued','reserved','confirmed','cancelled','expired','reversed')),
  expires_at timestamptz NOT NULL DEFAULT now() + interval '120 seconds',
  confirmed_at timestamptz
);
CREATE UNIQUE INDEX IF NOT EXISTS active_receipt ON challenges (branch_id, receipt)
  WHERE status IN ('issued','reserved','confirmed');
CREATE TABLE IF NOT EXISTS campaigns (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  branch_id text NOT NULL REFERENCES branches, title text NOT NULL,
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','approved','active','closed','rejected')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS support_cases (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts, message text NOT NULL,
  closed boolean NOT NULL DEFAULT false, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS audit (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  actor_id uuid NOT NULL REFERENCES accounts, action text NOT NULL, target text NOT NULL,
  reason text, created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE offer_versions
  ADD COLUMN IF NOT EXISTS starts_at timestamptz,
  ADD COLUMN IF NOT EXISTS ends_at timestamptz,
  ADD COLUMN IF NOT EXISTS total_limit integer CHECK (total_limit > 0),
  ADD COLUMN IF NOT EXISTS client_limit integer CHECK (client_limit > 0),
  ADD COLUMN IF NOT EXISTS schedule_span tstzrange GENERATED ALWAYS AS (tstzrange(starts_at, ends_at, '[)')) STORED;
CREATE INDEX IF NOT EXISTS challenges_offer_usage ON challenges (version_id, status, client_id);

ALTER TABLE accounts ADD COLUMN IF NOT EXISTS email_verified_at timestamptz;
ALTER TABLE sessions ADD COLUMN IF NOT EXISTS email_assured boolean NOT NULL DEFAULT false;
CREATE TABLE IF NOT EXISTS email_challenges (
  id uuid PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts ON DELETE CASCADE,
  code_hash text NOT NULL,
  expires_at timestamptz NOT NULL DEFAULT now() + interval '10 minutes',
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 5)
);
CREATE INDEX IF NOT EXISTS email_challenges_account ON email_challenges (account_id);

ALTER TABLE challenges ADD COLUMN IF NOT EXISTS commercial boolean NOT NULL DEFAULT false;
ALTER TABLE entitlements ADD COLUMN IF NOT EXISTS commercial boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS app_settings (
  revision integer GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  config jsonb NOT NULL,
  changed_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO app_settings (revision,config) VALUES (0,'{}') ON CONFLICT DO NOTHING;

ALTER TABLE accounts ADD COLUMN IF NOT EXISTS phone text UNIQUE;
ALTER TABLE accounts DROP CONSTRAINT IF EXISTS accounts_check;
ALTER TABLE accounts DROP CONSTRAINT IF EXISTS accounts_identity_check;
ALTER TABLE accounts ADD CONSTRAINT accounts_identity_check CHECK (
  (role='guest' AND email IS NULL AND password_hash IS NULL AND phone IS NULL) OR
  (role='client' AND phone IS NOT NULL AND email IS NULL AND password_hash IS NULL) OR
  (role<>'guest' AND phone IS NULL AND email IS NOT NULL AND password_hash IS NOT NULL)
);
CREATE TABLE IF NOT EXISTS whatsapp_connection (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  phone_number_id text NOT NULL,
  template_name text NOT NULL,
  template_language text NOT NULL,
  display_phone text NOT NULL,
  token_ciphertext text NOT NULL
);
CREATE TABLE IF NOT EXISTS phone_challenges (
  id uuid PRIMARY KEY,
  phone text NOT NULL UNIQUE,
  code_hash text NOT NULL,
  expires_at timestamptz NOT NULL DEFAULT now()+interval '5 minutes',
  sent_at timestamptz NOT NULL DEFAULT now(),
  attempts integer NOT NULL DEFAULT 0 CHECK (attempts BETWEEN 0 AND 5),
  consumed boolean NOT NULL DEFAULT false
);
ALTER TABLE phone_challenges
  ADD COLUMN IF NOT EXISTS send_day date NOT NULL DEFAULT CURRENT_DATE,
  ADD COLUMN IF NOT EXISTS sends_today integer NOT NULL DEFAULT 1 CHECK (sends_today BETWEEN 1 AND 10);

CREATE TABLE IF NOT EXISTS kaspi_connection (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  state text NOT NULL
);
CREATE TABLE IF NOT EXISTS subscription_plans (
  months integer PRIMARY KEY CHECK (months IN (1,6,12)),
  amount integer NOT NULL CHECK (amount BETWEEN 1 AND 1000000),
  active boolean NOT NULL DEFAULT false
);
CREATE TABLE IF NOT EXISTS subscription_payments (
  id uuid PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts,
  months integer NOT NULL CHECK (months IN (1,6,12)),
  amount integer NOT NULL CHECK (amount BETWEEN 1 AND 1000000),
  organization_id text NOT NULL,
  state text NOT NULL CHECK (state IN ('creating','unknown','pending','paid','closed')),
  bank_id text,
  payment_url text,
  created_at timestamptz NOT NULL DEFAULT now(),
  next_check_at timestamptz NOT NULL DEFAULT now(),
  paid_at timestamptz,
  UNIQUE (organization_id,bank_id)
);
CREATE UNIQUE INDEX IF NOT EXISTS subscription_one_open ON subscription_payments (account_id)
  WHERE state IN ('creating','unknown','pending');
CREATE INDEX IF NOT EXISTS subscription_reconcile ON subscription_payments (next_check_at) WHERE state='pending';
INSERT INTO subscription_plans (months,amount,active) VALUES (1,1,true),(6,2,true),(12,3,true)
ON CONFLICT (months) DO NOTHING;

ALTER TABLE campaigns
  ADD COLUMN IF NOT EXISTS fee integer NOT NULL DEFAULT 0 CHECK (fee BETWEEN 0 AND 1000000),
  ADD COLUMN IF NOT EXISTS banner bytea,
  ADD COLUMN IF NOT EXISTS banner_type text,
  ADD COLUMN IF NOT EXISTS offer_id text REFERENCES offers,
  ADD COLUMN IF NOT EXISTS starts_at timestamptz,
  ADD COLUMN IF NOT EXISTS ends_at timestamptz,
  ADD COLUMN IF NOT EXISTS position integer NOT NULL DEFAULT 0;
ALTER TABLE subscription_payments
  ADD COLUMN IF NOT EXISTS campaign_id bigint REFERENCES campaigns,
  ALTER COLUMN months DROP NOT NULL;
ALTER TABLE subscription_payments DROP CONSTRAINT IF EXISTS payment_purpose;
ALTER TABLE subscription_payments ADD CONSTRAINT payment_purpose CHECK ((months IS NULL) <> (campaign_id IS NULL));
DROP INDEX IF EXISTS subscription_one_open;
CREATE UNIQUE INDEX subscription_one_open ON subscription_payments (account_id)
  WHERE campaign_id IS NULL AND state IN ('creating','unknown','pending');
CREATE UNIQUE INDEX IF NOT EXISTS campaign_one_payment ON subscription_payments (campaign_id)
  WHERE campaign_id IS NOT NULL AND state IN ('creating','unknown','pending','paid');

CREATE TABLE IF NOT EXISTS campaign_events (
  campaign_id bigint REFERENCES campaigns,
  account_id uuid REFERENCES accounts ON DELETE CASCADE,
  day date NOT NULL,
  kind text CHECK (kind IN ('view','click')),
  PRIMARY KEY (campaign_id,account_id,day,kind)
);
ALTER TABLE campaign_events ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT now();
CREATE INDEX IF NOT EXISTS campaign_click_attribution ON campaign_events (account_id,created_at DESC) WHERE kind='click';
ALTER TABLE campaigns DROP CONSTRAINT IF EXISTS campaigns_status_check;
ALTER TABLE campaigns ADD CONSTRAINT campaigns_status_check
  CHECK (status IN ('requested','approved','active','paused','closed','rejected'));

ALTER TABLE branches
  ADD COLUMN IF NOT EXISTS latitude double precision CHECK (latitude BETWEEN -85.0511 AND 85.0511),
  ADD COLUMN IF NOT EXISTS longitude double precision CHECK (longitude BETWEEN -180 AND 180);
UPDATE branches SET latitude=43.2426, longitude=76.9290
WHERE id='forma-center' AND phone='+7 (000) 000-00-01' AND latitude IS NULL AND longitude IS NULL;
UPDATE branches SET latitude=43.2259, longitude=76.9175
WHERE id='line-bostandyk' AND phone='+7 (000) 000-00-02' AND latitude IS NULL AND longitude IS NULL;
UPDATE branches SET latitude=43.2306, longitude=76.9596
WHERE id='drive-medeu' AND phone='+7 (000) 000-00-03' AND latitude IS NULL AND longitude IS NULL;

CREATE TABLE IF NOT EXISTS shop_items (
  id uuid PRIMARY KEY,
  branch_id text NOT NULL REFERENCES branches,
  kind text NOT NULL CHECK (kind IN ('product','service')),
  title text NOT NULL,
  description text NOT NULL,
  price integer NOT NULL CHECK (price BETWEEN 0 AND 1000000),
  booking_minutes integer CHECK (booking_minutes BETWEEN 15 AND 480),
  active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (booking_minutes IS NULL OR kind='service'),
  CHECK (price>0 OR booking_minutes IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS shop_items_branch ON shop_items (branch_id, created_at DESC);
CREATE TABLE IF NOT EXISTS shop_orders (
  id uuid PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts,
  item_id uuid NOT NULL REFERENCES shop_items,
  title text NOT NULL,
  kind text NOT NULL,
  branch_id text NOT NULL REFERENCES branches,
  price integer NOT NULL CHECK (price BETWEEN 0 AND 1000000),
  bank text CHECK (bank IN ('kaspi','halyk')),
  booking_at timestamptz,
  booking_minutes integer,
  booking_confirmed boolean NOT NULL DEFAULT false,
  phone text,
  status text NOT NULL DEFAULT 'requested' CHECK (status IN ('requested','confirmed','sent','paid','completed','cancelled')),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  buyer_unread boolean NOT NULL DEFAULT false,
  seller_unread boolean NOT NULL DEFAULT true,
  CHECK ((price>0) = (bank IS NOT NULL)),
  CHECK ((booking_at IS NULL) = (booking_minutes IS NULL)),
  CHECK (NOT booking_confirmed OR booking_at IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS shop_orders_bookings ON shop_orders (item_id,booking_at)
  WHERE booking_confirmed AND status<>'cancelled';
CREATE INDEX IF NOT EXISTS shop_orders_client ON shop_orders (account_id,updated_at DESC);
CREATE INDEX IF NOT EXISTS shop_orders_branch ON shop_orders (branch_id,updated_at DESC);
CREATE TABLE IF NOT EXISTS shop_messages (
  id bigint GENERATED BY DEFAULT AS IDENTITY PRIMARY KEY,
  order_id uuid NOT NULL REFERENCES shop_orders,
  sender text NOT NULL CHECK (sender IN ('buyer','seller')),
  kind text NOT NULL CHECK (kind IN ('text','link','qr')),
  body text,
  image bytea,
  image_type text,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS shop_messages_order ON shop_messages (order_id,id);
CREATE TABLE IF NOT EXISTS shop_reviews (
  id uuid PRIMARY KEY,
  branch_id text NOT NULL REFERENCES branches,
  account_id uuid NOT NULL REFERENCES accounts,
  rating smallint NOT NULL CHECK (rating BETWEEN 1 AND 5),
  body text NOT NULL,
  hidden boolean NOT NULL DEFAULT false,
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (branch_id,account_id)
);
CREATE INDEX IF NOT EXISTS shop_reviews_branch ON shop_reviews (branch_id,updated_at DESC);
CREATE TABLE IF NOT EXISTS shop_order_notifications (
  order_id uuid NOT NULL REFERENCES shop_orders ON DELETE CASCADE,
  account_id uuid NOT NULL REFERENCES accounts,
  attempts integer NOT NULL DEFAULT 0,
  next_attempt timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (order_id,account_id)
);
