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
  ADD COLUMN IF NOT EXISTS promotion_id uuid,
  ALTER COLUMN months DROP NOT NULL;
ALTER TABLE subscription_payments DROP CONSTRAINT IF EXISTS payment_purpose;
ALTER TABLE subscription_payments ADD CONSTRAINT payment_purpose CHECK (num_nonnulls(months,campaign_id,promotion_id)=1);
DROP INDEX IF EXISTS subscription_one_open;
CREATE UNIQUE INDEX subscription_one_open ON subscription_payments (account_id)
  WHERE campaign_id IS NULL AND promotion_id IS NULL AND state IN ('creating','unknown','pending');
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

ALTER TABLE organizations ADD COLUMN IF NOT EXISTS description text NOT NULL DEFAULT '';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS club_terms text NOT NULL DEFAULT '';
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS verified boolean NOT NULL DEFAULT true;
ALTER TABLE branches ADD COLUMN IF NOT EXISTS district text;
CREATE TABLE IF NOT EXISTS brand_staff (
  organization_id text NOT NULL REFERENCES organizations,
  account_id uuid NOT NULL REFERENCES accounts,
  editorial boolean NOT NULL DEFAULT false,
  advertising boolean NOT NULL DEFAULT false,
  PRIMARY KEY (organization_id,account_id)
);
CREATE TABLE IF NOT EXISTS brand_media (
  id uuid PRIMARY KEY,
  organization_id text NOT NULL REFERENCES organizations,
  content_type text NOT NULL,
  bytes bytea NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS avatar_id uuid REFERENCES brand_media;
ALTER TABLE organizations ADD COLUMN IF NOT EXISTS cover_id uuid REFERENCES brand_media;
CREATE TABLE IF NOT EXISTS brand_posts (
  id uuid PRIMARY KEY,
  organization_id text NOT NULL REFERENCES organizations,
  branch_id text REFERENCES branches,
  body text NOT NULL,
  media uuid[] NOT NULL DEFAULT '{}',
  state text NOT NULL CHECK (state IN ('draft','published','deleted')),
  publish_at timestamptz,
  pinned boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS brand_posts_visible ON brand_posts (organization_id,publish_at DESC)
  WHERE state='published';
CREATE TABLE IF NOT EXISTS brand_follows (
  organization_id text NOT NULL REFERENCES organizations,
  account_id uuid NOT NULL REFERENCES accounts,
  PRIMARY KEY (organization_id,account_id)
);
CREATE TABLE IF NOT EXISTS social_interests (
  account_id uuid PRIMARY KEY REFERENCES accounts,
  personalization boolean NOT NULL DEFAULT true,
  interests text[] NOT NULL DEFAULT '{}',
  district text
);
CREATE TABLE IF NOT EXISTS post_actions (
  post_id uuid NOT NULL REFERENCES brand_posts,
  account_id uuid NOT NULL REFERENCES accounts,
  action text NOT NULL CHECK (action IN ('save','like')),
  PRIMARY KEY (post_id,account_id,action)
);
CREATE TABLE IF NOT EXISTS post_comments (
  id uuid PRIMARY KEY,
  post_id uuid NOT NULL REFERENCES brand_posts,
  account_id uuid NOT NULL REFERENCES accounts,
  body text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS organic_views (
  post_id uuid NOT NULL REFERENCES brand_posts,
  account_id uuid NOT NULL REFERENCES accounts,
  day date NOT NULL,
  PRIMARY KEY (post_id,account_id,day)
);
CREATE TABLE IF NOT EXISTS verified_reviews (
  id uuid PRIMARY KEY,
  organization_id text NOT NULL REFERENCES organizations,
  branch_id text NOT NULL REFERENCES branches,
  account_id uuid NOT NULL REFERENCES accounts,
  source_kind text NOT NULL CHECK (source_kind IN ('qr','booking')),
  source_id text NOT NULL,
  rating integer NOT NULL CHECK (rating BETWEEN 1 AND 5),
  body text NOT NULL,
  reply text,
  hidden_reason text,
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (source_kind,source_id)
);
CREATE TABLE IF NOT EXISTS review_reports (
  review_id uuid NOT NULL REFERENCES verified_reviews ON DELETE CASCADE,
  account_id uuid NOT NULL REFERENCES accounts,
  reason text NOT NULL,
  resolved_at timestamptz,
  PRIMARY KEY (review_id,account_id)
);
CREATE TABLE IF NOT EXISTS feed_promotions (
  id uuid PRIMARY KEY,
  organization_id text NOT NULL REFERENCES organizations,
  branch_id text NOT NULL REFERENCES branches,
  city_id text NOT NULL REFERENCES cities,
  post_id uuid REFERENCES brand_posts,
  booking_item_id uuid REFERENCES shop_items,
  body text,
  media uuid[] NOT NULL DEFAULT '{}',
  objective text NOT NULL CHECK (objective IN ('profile','booking','visit')),
  districts text[] NOT NULL DEFAULT '{}',
  interests text[] NOT NULL DEFAULT '{}',
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  daily_budget integer NOT NULL CHECK (daily_budget>0),
  total_budget integer NOT NULL CHECK (total_budget>=daily_budget),
  state text NOT NULL DEFAULT 'draft' CHECK (state IN ('draft','submitted','approved','rejected','active','paused')),
  moderation_reason text,
  manual_paid_at timestamptz,
  payment_reference text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (ends_at>starts_at),
  CHECK ((post_id IS NULL) <> (body IS NULL))
);
CREATE TABLE IF NOT EXISTS feed_ad_views (
  id uuid PRIMARY KEY,
  promotion_id uuid NOT NULL REFERENCES feed_promotions,
  account_id uuid NOT NULL REFERENCES accounts,
  day date NOT NULL,
  cost integer NOT NULL CHECK (cost>0),
  served_at timestamptz NOT NULL DEFAULT now(),
  clicked_at timestamptz
);
CREATE INDEX IF NOT EXISTS ad_views_promotion ON feed_ad_views (promotion_id,day,account_id);
CREATE INDEX IF NOT EXISTS ad_views_clicked ON feed_ad_views (account_id,clicked_at DESC) WHERE clicked_at IS NOT NULL;
CREATE TABLE IF NOT EXISTS feed_hidden_ads (
  promotion_id uuid NOT NULL REFERENCES feed_promotions,
  account_id uuid NOT NULL REFERENCES accounts,
  PRIMARY KEY (promotion_id,account_id)
);
ALTER TABLE shop_orders ADD COLUMN IF NOT EXISTS ad_view_id uuid REFERENCES feed_ad_views;
ALTER TABLE shop_orders ADD COLUMN IF NOT EXISTS completed_at timestamptz;
ALTER TABLE subscription_payments DROP CONSTRAINT IF EXISTS subscription_payments_promotion_id_fkey;
ALTER TABLE subscription_payments ADD CONSTRAINT subscription_payments_promotion_id_fkey
  FOREIGN KEY (promotion_id) REFERENCES feed_promotions;
ALTER TABLE subscription_payments DROP CONSTRAINT IF EXISTS payment_purpose;
ALTER TABLE subscription_payments ADD CONSTRAINT payment_purpose CHECK (num_nonnulls(months,campaign_id,promotion_id)=1);
DROP INDEX IF EXISTS subscription_one_open;
CREATE UNIQUE INDEX subscription_one_open ON subscription_payments (account_id)
  WHERE campaign_id IS NULL AND promotion_id IS NULL AND state IN ('creating','unknown','pending');
CREATE UNIQUE INDEX IF NOT EXISTS promotion_one_payment ON subscription_payments (promotion_id)
  WHERE promotion_id IS NOT NULL AND state IN ('creating','unknown','pending','paid');

CREATE TABLE IF NOT EXISTS referral_identities (
  phone_key text PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts,
  invited_by uuid REFERENCES accounts,
  credited_at timestamptz NOT NULL DEFAULT now(),
  CHECK (account_id IS DISTINCT FROM invited_by)
);
CREATE INDEX IF NOT EXISTS referrals_inviter ON referral_identities (invited_by);
CREATE TABLE IF NOT EXISTS referral_rewards (
  account_id uuid NOT NULL REFERENCES accounts,
  milestone integer NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (account_id,milestone)
);
CREATE TABLE IF NOT EXISTS chat_settings (
  account_id uuid PRIMARY KEY REFERENCES accounts,
  handle text UNIQUE NOT NULL,
  display_name text NOT NULL DEFAULT 'Участник',
  allow_direct boolean NOT NULL DEFAULT true,
  allow_groups boolean NOT NULL DEFAULT true
);
CREATE TABLE IF NOT EXISTS social_chats (
  id uuid PRIMARY KEY,
  creator uuid NOT NULL REFERENCES accounts,
  title text NOT NULL,
  direct_key text UNIQUE,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS social_chat_members (
  chat_id uuid NOT NULL REFERENCES social_chats,
  account_id uuid NOT NULL REFERENCES accounts,
  muted boolean NOT NULL DEFAULT false,
  read_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (chat_id,account_id)
);
CREATE INDEX IF NOT EXISTS social_chat_account ON social_chat_members (account_id);
CREATE TABLE IF NOT EXISTS social_messages (
  id uuid PRIMARY KEY,
  chat_id uuid NOT NULL REFERENCES social_chats,
  account_id uuid NOT NULL REFERENCES accounts,
  body text,
  brand_id text REFERENCES organizations,
  post_id uuid REFERENCES brand_posts,
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (body IS NOT NULL OR brand_id IS NOT NULL)
);
CREATE INDEX IF NOT EXISTS social_messages_chat ON social_messages (chat_id,created_at DESC);
CREATE TABLE IF NOT EXISTS chat_blocks (
  owner_id uuid NOT NULL REFERENCES accounts,
  blocked_id uuid NOT NULL REFERENCES accounts,
  PRIMARY KEY (owner_id,blocked_id)
);
CREATE TABLE IF NOT EXISTS chat_reports (
  message_id uuid NOT NULL REFERENCES social_messages,
  account_id uuid NOT NULL REFERENCES accounts,
  reason text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (message_id,account_id)
);
CREATE TABLE IF NOT EXISTS social_meetings (
  id uuid PRIMARY KEY,
  chat_id uuid NOT NULL REFERENCES social_chats,
  organizer uuid NOT NULL REFERENCES accounts,
  title text NOT NULL,
  winning_option uuid,
  join_code uuid UNIQUE,
  booking_id uuid UNIQUE REFERENCES shop_orders,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS meeting_options (
  id uuid PRIMARY KEY,
  meeting_id uuid NOT NULL REFERENCES social_meetings,
  branch_id text NOT NULL REFERENCES branches,
  item_id uuid REFERENCES shop_items,
  starts_at timestamptz NOT NULL
);
CREATE TABLE IF NOT EXISTS meeting_votes (
  meeting_id uuid NOT NULL REFERENCES social_meetings,
  account_id uuid NOT NULL REFERENCES accounts,
  option_id uuid REFERENCES meeting_options,
  rsvp text NOT NULL CHECK (rsvp IN ('going','maybe','no')),
  PRIMARY KEY (meeting_id,account_id)
);
CREATE TABLE IF NOT EXISTS discount_policy (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  base_percent integer NOT NULL DEFAULT 1 CHECK (base_percent BETWEEN 1 AND 100)
);
INSERT INTO discount_policy DEFAULT VALUES ON CONFLICT DO NOTHING;
CREATE TABLE IF NOT EXISTS discount_policy_history (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  old_percent integer NOT NULL,
  new_percent integer NOT NULL,
  actor_id uuid NOT NULL REFERENCES accounts,
  changed_at timestamptz NOT NULL DEFAULT now(),
  reason text NOT NULL
);
ALTER TABLE branches ADD COLUMN IF NOT EXISTS club_discount_override boolean NOT NULL DEFAULT false;
ALTER TABLE branches ADD COLUMN IF NOT EXISTS club_discount_percent integer CHECK (club_discount_percent BETWEEN 1 AND 100);
ALTER TABLE challenges ALTER COLUMN version_id DROP NOT NULL;
ALTER TABLE challenges ADD COLUMN IF NOT EXISTS checkout_offer_id text REFERENCES offers;
ALTER TABLE challenges ADD COLUMN IF NOT EXISTS applied_percent integer CHECK (applied_percent BETWEEN 1 AND 100);
ALTER TABLE challenges ADD COLUMN IF NOT EXISTS discount_kind text CHECK (discount_kind IN ('base','club'));
ALTER TABLE challenges ADD COLUMN IF NOT EXISTS calculation_total integer
  GENERATED ALWAYS AS (amount-discount) STORED;
CREATE TABLE IF NOT EXISTS membership_gifts (
  reference text PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts,
  actor_id uuid NOT NULL REFERENCES accounts,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE shop_orders ADD COLUMN IF NOT EXISTS party_size integer NOT NULL DEFAULT 1 CHECK (party_size BETWEEN 1 AND 50);

CREATE TABLE IF NOT EXISTS guide_periods (
  id uuid PRIMARY KEY,
  title text NOT NULL,
  starts_at timestamptz NOT NULL,
  ends_at timestamptz NOT NULL,
  target_posts integer NOT NULL CHECK (target_posts BETWEEN 3 AND 30),
  min_visits integer NOT NULL CHECK (min_visits>=2 AND min_visits<=target_posts),
  engagement integer NOT NULL CHECK (engagement>=0),
  winners_limit integer NOT NULL CHECK (winners_limit>0),
  CHECK (ends_at>starts_at)
);
CREATE TABLE IF NOT EXISTS guide_entries (
  id uuid PRIMARY KEY,
  period_id uuid NOT NULL REFERENCES guide_periods,
  account_id uuid NOT NULL REFERENCES accounts,
  brand_id text NOT NULL REFERENCES organizations,
  branch_id text NOT NULL REFERENCES branches,
  body text NOT NULL,
  visit_kind text,
  visit_id text,
  state text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending','approved','rejected','deleted')),
  reason text,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (period_id,account_id,brand_id)
);
CREATE TABLE IF NOT EXISTS guide_reactions (
  entry_id uuid NOT NULL REFERENCES guide_entries,
  account_id uuid NOT NULL REFERENCES accounts,
  action text NOT NULL CHECK (action IN ('save','plan')),
  PRIMARY KEY (entry_id,account_id,action)
);
CREATE TABLE IF NOT EXISTS guide_winners (
  period_id uuid NOT NULL REFERENCES guide_periods,
  account_id uuid NOT NULL REFERENCES accounts,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (period_id,account_id)
);

ALTER TABLE challenges ADD COLUMN IF NOT EXISTS applied_basis_points integer
  CHECK (applied_basis_points BETWEEN 1 AND 10000);
ALTER TABLE challenges ADD COLUMN IF NOT EXISTS loyalty_tier text
  CHECK (loyalty_tier IN ('start','plus','premium','vip'));

ALTER TABLE challenges DROP CONSTRAINT IF EXISTS challenges_discount_kind_check;
ALTER TABLE challenges ADD CONSTRAINT challenges_discount_kind_check CHECK (discount_kind IN ('base','loyalty','club'));
CREATE INDEX IF NOT EXISTS challenges_loyalty_total ON challenges (client_id)
  WHERE status='confirmed' AND commercial;
ALTER TABLE shop_orders ADD COLUMN IF NOT EXISTS reschedule_at timestamptz;
CREATE UNIQUE INDEX IF NOT EXISTS feed_promotions_manual_payment
  ON feed_promotions (payment_reference) WHERE manual_paid_at IS NOT NULL;

CREATE TABLE IF NOT EXISTS ad_delivery_settings (
  id boolean PRIMARY KEY DEFAULT true CHECK (id),
  config jsonb NOT NULL DEFAULT '{}'
);
INSERT INTO ad_delivery_settings DEFAULT VALUES ON CONFLICT DO NOTHING;
CREATE TABLE IF NOT EXISTS reward_devices (
  id text PRIMARY KEY,
  platform text NOT NULL CHECK (platform IN ('android','ios')),
  account_id uuid NOT NULL REFERENCES accounts,
  verified_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS reward_nonces (
  nonce uuid PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts,
  installation uuid NOT NULL,
  platform text NOT NULL CHECK (platform IN ('android','ios')),
  expires_at timestamptz NOT NULL DEFAULT now()+interval '3 minutes',
  used boolean NOT NULL DEFAULT false
);
CREATE TABLE IF NOT EXISTS reward_cohorts (
  account_id uuid PRIMARY KEY REFERENCES accounts,
  eligible boolean NOT NULL,
  assigned_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS reward_attempts (
  id uuid PRIMARY KEY,
  account_id uuid NOT NULL REFERENCES accounts,
  device_id text NOT NULL REFERENCES reward_devices,
  ad_unit text NOT NULL,
  threshold integer NOT NULL CHECK (threshold>0),
  reward_seconds integer NOT NULL CHECK (reward_seconds=86400),
  state text NOT NULL DEFAULT 'started' CHECK (state IN ('started','ready','activated','expired')),
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT now()+interval '48 hours',
  activated_at timestamptz,
  access_until timestamptz
);
CREATE UNIQUE INDEX IF NOT EXISTS reward_open_attempt ON reward_attempts (account_id)
  WHERE state IN ('started','ready');
CREATE INDEX IF NOT EXISTS reward_account_attempts ON reward_attempts (account_id, state, access_until);
CREATE TABLE IF NOT EXISTS reward_views (
  id uuid PRIMARY KEY,
  attempt_id uuid NOT NULL REFERENCES reward_attempts,
  requested_at timestamptz NOT NULL DEFAULT now(),
  transaction_id text UNIQUE,
  verified_at timestamptz
);
CREATE TABLE IF NOT EXISTS network_ad_totals (
  day date NOT NULL,
  network text NOT NULL CHECK (network IN ('admob','yandex')),
  platform text NOT NULL CHECK (platform IN ('android','ios')),
  impressions integer NOT NULL CHECK (impressions>=0),
  clicks integer NOT NULL CHECK (clicks>=0 AND clicks<=impressions),
  revenue_minor bigint NOT NULL CHECK (revenue_minor>=0),
  currency text NOT NULL CHECK (currency ~ '^[A-Z]{3}$'),
  PRIMARY KEY (day,network,platform,currency)
);
CREATE TABLE IF NOT EXISTS ad_creatives (
  id uuid PRIMARY KEY,
  organization_id text NOT NULL REFERENCES organizations,
  branch_id text NOT NULL REFERENCES branches,
  booking_item_id uuid REFERENCES shop_items,
  body text NOT NULL,
  media uuid[] NOT NULL DEFAULT '{}',
  surface text NOT NULL CHECK (surface IN ('hero','footer','feed','library')),
  active boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now()
);
