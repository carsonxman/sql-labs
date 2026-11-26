-- ====================================================================
-- ЛАБОРАТОРНАЯ РАБОТА №5
-- Тема: Транзакции, целостность данных и серверная логика
-- База данных: marketplace (PostgreSQL)
-- Выполнил: Студент группы БВТ2503 Данилов Всеволод Александрович
-- Преподаватель: Юлия Александровна Полуян
-- ====================================================================


-- ====================================================================
-- ПОДГОТОВКА ИДЕМПОТЕНТНОЙ СРЕДЫ ДЛЯ ПОВТОРНОГО ЗАПУСКА СКРИПТА
-- Примечание: создает необходимые объекты схемы (если отсутствуют)
-- и приводит тестовые позиции к воспроизводимому исходному состоянию.
-- ====================================================================

CREATE TABLE IF NOT EXISTS product_price_audit (
    id          BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    product_id  BIGINT NOT NULL REFERENCES products(id) ON DELETE CASCADE,
    old_price   NUMERIC(12,2) NOT NULL,
    new_price   NUMERIC(12,2) NOT NULL,
    changed_by  TEXT NOT NULL DEFAULT current_user,
    changed_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE products
    ADD COLUMN IF NOT EXISTS avg_rating NUMERIC(3,2) NOT NULL DEFAULT 0.00;


-- ====================================================================
-- РАЗДЕЛ 1. ТРАНЗАКЦИИ, СВОЙСТВА ACID, COMMIT, SAVEPOINT И ROLLBACK
-- Задание 1: Продемонстрируйте работу транзакции: выполните связанные
-- изменения между BEGIN и COMMIT, затем повторите сценарий с намеренной
-- ошибкой и ROLLBACK, показав, что изменения отменены.
-- ====================================================================

-- Приводим складские остатки демонстрационных товаров (id = 1, 2, 8)
-- к исходным значениям из ЛР №2 для полной воспроизводимости результатов.
UPDATE stock SET quantity = 50, updated_at = now() WHERE product_id = 1;
UPDATE stock SET quantity = 20, updated_at = now() WHERE product_id = 2;
UPDATE stock SET quantity = 10, updated_at = now() WHERE product_id = 8;

-- 1.1. Успешная транзакция (BEGIN ... COMMIT)
-- Снимок состояния ДО транзакции:
SELECT
    s.product_id,
    p.title,
    s.quantity                                        AS stock_before,
    (SELECT COUNT(*) FROM orders WHERE user_id = 1)   AS user1_orders_before
FROM stock AS s
JOIN products AS p ON p.id = s.product_id
WHERE s.product_id = 1;

BEGIN;
    -- Шаг 1: создаём заголовок заказа для пользователя id = 1
    INSERT INTO orders (user_id, status, total_amount)
    VALUES (1, 'created', 69980.00);

    -- Шаг 2: добавляем позицию заказа (2 шт. Смартфон Galaxy A54 по 34990.00)
    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (currval(pg_get_serial_sequence('orders', 'id')), 1, 2, 34990.00);

    -- Шаг 3: уменьшаем складской остаток
    UPDATE stock
    SET quantity = quantity - 2,
        updated_at = now()
    WHERE product_id = 1;
COMMIT;

-- Проверка ПОСЛЕ COMMIT (остаток уменьшился с 50 до 48, заказ и позиция сохранены):
SELECT
    o.id            AS order_id,
    o.user_id,
    o.status,
    o.total_amount,
    oi.product_id,
    oi.quantity     AS ordered_qty,
    s.quantity      AS stock_after
FROM orders AS o
JOIN order_items AS oi ON oi.order_id = o.id
JOIN stock AS s        ON s.product_id = oi.product_id
WHERE o.user_id = 1
ORDER BY o.id DESC
LIMIT 1;


-- 1.2. Транзакция с точкой сохранения (SAVEPOINT), намеренной ошибкой и ROLLBACK
-- Снимок состояния ДО отката (товар id = 8 «Велосипед горный Stels», остаток = 10):
SELECT
    s.product_id,
    p.title,
    s.quantity                                        AS stock_before,
    (SELECT COUNT(*) FROM orders WHERE user_id = 2)   AS user2_orders_before
FROM stock AS s
JOIN products AS p ON p.id = s.product_id
WHERE s.product_id = 8;

-- 1.2.1. Явный откат через SAVEPOINT и ROLLBACK:
BEGIN;
    INSERT INTO orders (user_id, status, total_amount)
    VALUES (2, 'created', 189000.00);

    SAVEPOINT sp_before_items;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (currval(pg_get_serial_sequence('orders', 'id')), 8, 10, 18900.00);

    -- Частичный откат до точки сохранения (позиция отменена, заголовок ещё в транзакции)
    ROLLBACK TO SAVEPOINT sp_before_items;
-- Полный откат всей транзакции (отменяется и созданный заголовок заказа)
ROLLBACK;

-- 1.2.2. Сценарий с намеренным нарушением CHECK (quantity >= 0) и автоматическим откатом:
DO $$
DECLARE
    v_order_id BIGINT;
BEGIN
    INSERT INTO orders (user_id, status, total_amount)
    VALUES (2, 'created', 1890000.00)
    RETURNING id INTO v_order_id;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (v_order_id, 8, 100, 18900.00);

    -- Намеренная ошибка: попытка списать 100 шт. при наличии только 10 шт.
    -- Нарушает ограничение stock_quantity_check (quantity >= 0).
    UPDATE stock
    SET quantity = quantity - 100
    WHERE product_id = 8;

EXCEPTION
    WHEN check_violation THEN
        RAISE NOTICE 'Намеренная ошибка перехвачена (%). Все изменения транзакции отменены (ROLLBACK).', SQLERRM;
END;
$$;

-- Проверка ПОСЛЕ ROLLBACK и перехвата ошибки:
-- Количество заказов пользователя id = 2 и остаток товара id = 8 (10) не изменились!
SELECT
    s.product_id,
    p.title,
    s.quantity                                        AS stock_after_rollback,
    (SELECT COUNT(*) FROM orders WHERE user_id = 2)   AS user2_orders_after_rollback
FROM stock AS s
JOIN products AS p ON p.id = s.product_id
WHERE s.product_id = 8;


-- ====================================================================
-- РАЗДЕЛ 2. ФУНКЦИЯ PL/pgSQL ДЛЯ АТОМАРНОГО ОФОРМЛЕНИЯ ЗАКАЗА
-- Задание 2: Реализуйте функцию на PL/pgSQL, атомарно оформляющую заказ:
-- она создаёт заказ и его позиции и уменьшает остаток, а при нехватке
-- товара возбуждает исключение и не оставляет частичных изменений.
-- ====================================================================

CREATE OR REPLACE FUNCTION place_order(
    p_user_id    BIGINT,
    p_product_id BIGINT,
    p_qty        INTEGER
)
RETURNS BIGINT
LANGUAGE plpgsql
AS $$
DECLARE
    v_order_id  BIGINT;
    v_price     NUMERIC(12,2);
    v_is_active BOOLEAN;
    v_stock_qty INTEGER;
BEGIN
    -- Проверка корректности заказываемого количества
    IF p_qty IS NULL OR p_qty <= 0 THEN
        RAISE EXCEPTION 'Количество товара должно быть положительным (передано: %)', p_qty;
    END IF;

    -- Проверка существования покупателя
    PERFORM 1 FROM users WHERE id = p_user_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Пользователь с id=% не найден', p_user_id;
    END IF;

    -- Получаем цену и блокируем строку остатка FOR UPDATE (защита от race condition)
    SELECT p.price, p.is_active, s.quantity
    INTO v_price, v_is_active, v_stock_qty
    FROM products AS p
    JOIN stock    AS s ON s.product_id = p.id
    WHERE p.id = p_product_id
    FOR UPDATE OF s;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Товар с id=% не найден на складе', p_product_id;
    END IF;

    IF NOT v_is_active THEN
        RAISE EXCEPTION 'Товар с id=% снят с продажи (is_active = FALSE)', p_product_id;
    END IF;

    IF v_stock_qty < p_qty THEN
        RAISE EXCEPTION 'Недостаточно товара на складе (product_id=%, доступно=%, запрошено=%)',
            p_product_id, v_stock_qty, p_qty;
    END IF;

    -- Атомарное создание заказа, позиции и списание остатка
    INSERT INTO orders (user_id, status, total_amount)
    VALUES (p_user_id, 'created', v_price * p_qty)
    RETURNING id INTO v_order_id;

    INSERT INTO order_items (order_id, product_id, quantity, unit_price)
    VALUES (v_order_id, p_product_id, p_qty, v_price);

    UPDATE stock
    SET quantity   = quantity - p_qty,
        updated_at = now()
    WHERE product_id = p_product_id;

    RETURN v_order_id;
END;
$$;

-- 2.1. Успешное оформление заказа через функцию place_order:
-- Покупатель id = 1 заказывает 2 шт. товара id = 2 («Смартфон iPhone 15», остаток 20 -> 18)
SELECT place_order(1, 2, 2) AS created_order_id;

SELECT
    o.id            AS order_id,
    o.user_id,
    o.status,
    o.total_amount,
    p.title         AS product_title,
    oi.quantity     AS ordered_qty,
    s.quantity      AS remaining_stock
FROM orders AS o
JOIN order_items AS oi ON oi.order_id = o.id
JOIN products AS p     ON p.id = oi.product_id
JOIN stock AS s        ON s.product_id = p.id
WHERE o.user_id = 1
ORDER BY o.id DESC
LIMIT 1;

-- 2.2. Попытка оформить заказ при нехватке товара (возбуждается исключение, откат изменений):
SELECT COUNT(*) AS orders_count_before_fail FROM orders WHERE user_id = 1;

DO $$
DECLARE
    v_failed_order_id BIGINT;
BEGIN
    v_failed_order_id := place_order(1, 8, 100);
EXCEPTION
    WHEN OTHERS THEN
        RAISE NOTICE 'Исключение при вызове place_order: %', SQLERRM;
END;
$$;

SELECT
    (SELECT COUNT(*) FROM orders WHERE user_id = 1) AS orders_count_after_fail,
    (SELECT quantity FROM stock WHERE product_id = 8) AS product8_stock_unchanged;


-- ====================================================================
-- РАЗДЕЛ 3. ФУНКЦИЯ РАСЧЕТА СВОДНОГО ПОКАЗАТЕЛЯ (ВЫРУЧКА ПРОДАВЦА)
-- Задание 3: Реализуйте функцию, возвращающую сводный показатель
-- (например, выручку продавца за период) с использованием переменных
-- и запроса внутри функции.
-- ====================================================================

CREATE OR REPLACE FUNCTION get_seller_revenue(
    p_seller_id BIGINT,
    p_date_from DATE,
    p_date_to   DATE
)
RETURNS NUMERIC(12,2)
LANGUAGE plpgsql
AS $$
DECLARE
    v_store_name   TEXT;
    v_orders_count INTEGER := 0;
    v_revenue      NUMERIC(12,2) := 0.00;
BEGIN
    IF p_date_from > p_date_to THEN
        RAISE EXCEPTION 'Некорректный период: дата начала (%) больше даты окончания (%)',
            p_date_from, p_date_to;
    END IF;

    SELECT store_name
    INTO v_store_name
    FROM sellers
    WHERE id = p_seller_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Продавец с id=% не найден', p_seller_id;
    END IF;

    -- Расчет выручки по оплаченным, отправленным и доставленным заказам за период
    SELECT
        COALESCE(SUM(oi.quantity * oi.unit_price), 0.00),
        COUNT(DISTINCT o.id)
    INTO v_revenue, v_orders_count
    FROM order_items AS oi
    JOIN orders      AS o ON o.id = oi.order_id
    JOIN products    AS p ON p.id = oi.product_id
    WHERE p.seller_id = p_seller_id
      AND o.status IN ('paid', 'shipped', 'delivered')
      AND o.created_at::date BETWEEN p_date_from AND p_date_to;

    RAISE NOTICE 'Продавец "%" (id=%): успешных заказов = %, выручка = % руб.',
        v_store_name, p_seller_id, v_orders_count, v_revenue;

    RETURN v_revenue;
END;
$$;

-- Демонстрация работы функции для всех продавцов за 180 и 30 дней:
SELECT
    s.id         AS seller_id,
    s.store_name,
    get_seller_revenue(s.id, (CURRENT_DATE - INTERVAL '180 days')::date, CURRENT_DATE) AS revenue_180_days,
    get_seller_revenue(s.id, (CURRENT_DATE - INTERVAL '30 days')::date, CURRENT_DATE)  AS revenue_30_days
FROM sellers AS s
ORDER BY revenue_180_days DESC;


-- ====================================================================
-- РАЗДЕЛ 4. ТРИГГЕР АУДИТА ИЗМЕНЕНИЯ ЦЕНЫ ТОВАРА
-- Задание 4: Создайте триггер аудита: при изменении цены товара старое
-- и новое значение автоматически заносятся в таблицу журнала.
-- ====================================================================

CREATE OR REPLACE FUNCTION log_product_price_change()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF OLD.price IS DISTINCT FROM NEW.price THEN
        INSERT INTO product_price_audit (product_id, old_price, new_price, changed_by, changed_at)
        VALUES (NEW.id, OLD.price, NEW.price, current_user, now());
    END IF;

    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_product_price_audit ON products;

CREATE TRIGGER trg_product_price_audit
AFTER UPDATE OF price ON products
FOR EACH ROW
EXECUTE FUNCTION log_product_price_change();

-- Демонстрация работы триггера аудита:
TRUNCATE TABLE product_price_audit RESTART IDENTITY;

-- 1) Повышение цены на товар id = 1 («Смартфон Galaxy A54»: 34990.00 -> 36990.00)
UPDATE products SET price = 36990.00 WHERE id = 1;

-- 2) Обновление описания без изменения цены (триггер НЕ должен создавать запись)
UPDATE products SET description = '6.4", 128 ГБ, акция' WHERE id = 1;

-- 3) Корректировка цены обратно к исходной (36990.00 -> 34990.00) и восстановление описания
UPDATE products SET price = 34990.00, description = '6.4", 128 ГБ' WHERE id = 1;

-- Просмотр журнала аудита цен:
SELECT
    a.id          AS audit_id,
    a.product_id,
    p.title       AS product_title,
    a.old_price,
    a.new_price,
    a.changed_by,
    a.changed_at
FROM product_price_audit AS a
JOIN products AS p ON p.id = a.product_id
ORDER BY a.id;


-- ====================================================================
-- РАЗДЕЛ 5. ТРИГГЕР ПОДДЕРЖАНИЯ ДЕНОРМАЛИЗОВАННОГО ПОЛЯ (AVG_RATING)
-- Задание 5: Создайте триггер, поддерживающий денормализованное поле
-- (например, средний рейтинг товара пересчитывается при добавлении отзыва).
-- ====================================================================

CREATE OR REPLACE FUNCTION refresh_product_avg_rating()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_target_product_id BIGINT;
BEGIN
    v_target_product_id := COALESCE(NEW.product_id, OLD.product_id);

    UPDATE products
    SET avg_rating = COALESCE((
        SELECT ROUND(AVG(score)::numeric, 2)
        FROM reviews
        WHERE product_id = v_target_product_id
    ), 0.00)
    WHERE id = v_target_product_id;

    -- Если при UPDATE отзыв перенесли на другой товар, пересчитываем и прежний товар
    IF TG_OP = 'UPDATE' AND OLD.product_id IS DISTINCT FROM NEW.product_id THEN
        UPDATE products
        SET avg_rating = COALESCE((
            SELECT ROUND(AVG(score)::numeric, 2)
            FROM reviews
            WHERE product_id = OLD.product_id
        ), 0.00)
        WHERE id = OLD.product_id;
    END IF;

    RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_refresh_product_avg_rating ON reviews;

CREATE TRIGGER trg_refresh_product_avg_rating
AFTER INSERT OR UPDATE OF score, product_id OR DELETE ON reviews
FOR EACH ROW
EXECUTE FUNCTION refresh_product_avg_rating();

-- Начальная синхронизация денормализованного поля и очистка тестовых отзывов
DELETE FROM reviews WHERE product_id = 1 AND user_id IN (1, 2);

UPDATE products
SET avg_rating = COALESCE((
    SELECT ROUND(AVG(score)::numeric, 2)
    FROM reviews
    WHERE product_id = products.id
), 0.00)
WHERE id = 1;

-- Шаг 1: Добавление двух отзывов на товар id = 1 (оценки 5 и 4 -> средний 4.50)
INSERT INTO reviews (user_id, product_id, score, comment) VALUES
(1, 1, 5, 'Отличный смартфон, работает быстро'),
(2, 1, 4, 'Хороший экран, но зарядка могла быть быстрее');

SELECT id, title, avg_rating AS avg_rating_after_insert
FROM products
WHERE id = 1;

-- Шаг 2: Обновление оценки второго отзыва с 4 на 3 (оценки 5 и 3 -> средний 4.00)
UPDATE reviews
SET score = 3, comment = 'Средняя автономность'
WHERE user_id = 2 AND product_id = 1;

SELECT id, title, avg_rating AS avg_rating_after_update
FROM products
WHERE id = 1;

-- Шаг 3: Удаление второго отзыва (остается оценка 5 -> средний 5.00)
DELETE FROM reviews
WHERE user_id = 2 AND product_id = 1;

SELECT id, title, avg_rating AS avg_rating_after_delete
FROM products
WHERE id = 1;
