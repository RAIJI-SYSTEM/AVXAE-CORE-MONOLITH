-- Valor sugerido no mural (referência para os motoristas; quem decide é a oferta escolhida).
ALTER TABLE board_requests ADD COLUMN IF NOT EXISTS suggested_price NUMERIC(10, 2);
ALTER TABLE board_requests ADD CONSTRAINT chk_board_suggested_price CHECK (suggested_price IS NULL OR suggested_price > 0);

-- O pedido PÚBLICO de frete das empresas passou a ser um pedido do mural (uma lista só para o
-- motorista). Os que estavam em aberto vão para o mural com as ofertas pendentes; o frete antigo
-- fica cancelado no histórico. A proposta DIRETA continua sendo frete.
CREATE TEMP TABLE moved_freights ON COMMIT DROP AS
SELECT f.id AS freight_id, gen_random_uuid() AS board_id
  FROM freight_requests f
 WHERE f.target_driver_sub IS NULL AND f.status = 'OPEN' AND f.deleted_at IS NULL
   AND f.desired_date > (NOW() AT TIME ZONE 'America/Sao_Paulo');

INSERT INTO board_requests (id, kind, requester_sub, requester_name, company_id, status,
        origin_city, origin_state, origin_location, origin_address,
        destination_city, destination_state, destination_location, destination_address,
        desired_at, notes, package_size, description, weight_kg, length_cm, width_cm, height_cm, fragile,
        declared_value, recipient_name, recipient_phone, suggested_price, created_by, created_at)
SELECT m.board_id, 'PACKAGE', f.created_by_sub, COALESCE(c.trade_name, c.legal_name), f.company_id, 'OPEN',
       f.origin_city, f.origin_state, f.origin_location, f.origin_address,
       f.destination_city, f.destination_state, f.destination_location, f.destination_address,
       f.desired_date, f.notes, f.package_size, f.description, f.weight_kg, f.length_cm, f.width_cm, f.height_cm,
       f.fragile, f.declared_value, f.recipient_name, f.recipient_phone,
       CASE WHEN f.offered_price > 0 THEN f.offered_price END, f.created_by_sub, f.created_at
  FROM moved_freights m
  JOIN freight_requests f ON f.id = m.freight_id
  JOIN companies c ON c.id = f.company_id;

INSERT INTO board_offers (id, request_id, driver_sub, driver_name, price, message, vehicle_id, status, created_by, created_at)
SELECT gen_random_uuid(), m.board_id, o.driver_sub, o.driver_name, o.price, o.message, o.vehicle_id, 'PENDING',
       o.driver_sub, o.created_at
  FROM moved_freights m
  JOIN freight_offers o ON o.request_id = m.freight_id
 WHERE o.status = 'PENDING' AND o.deleted_at IS NULL AND o.price > 0;

UPDATE freight_offers SET status = 'WITHDRAWN', updated_at = NOW()
 WHERE status = 'PENDING' AND request_id IN (SELECT freight_id FROM moved_freights);

-- Também os públicos que venceram em aberto: não há mais como fechá-los
UPDATE freight_requests SET status = 'CANCELLED', closed_at = NOW(), updated_at = NOW(),
       decline_reason = CASE WHEN id IN (SELECT freight_id FROM moved_freights)
                             THEN 'Movido para o mural da região' ELSE 'Vencido' END
 WHERE target_driver_sub IS NULL AND status = 'OPEN' AND deleted_at IS NULL;
UPDATE freight_offers SET status = 'WITHDRAWN', updated_at = NOW()
 WHERE status = 'PENDING' AND request_id IN (SELECT id FROM freight_requests WHERE target_driver_sub IS NULL AND status = 'CANCELLED');
