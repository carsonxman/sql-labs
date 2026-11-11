-- ====================================================================
-- ЛАБОРАТОРНАЯ РАБОТА №4
-- Тема: Оконные функции и аналитика данных
-- База данных: marketplace (PostgreSQL)
-- Выполнил: Студент группы БВТ2503 Данилов Всеволод Александрович
-- Преподаватель: Юлия Александровна Полуян
-- ====================================================================

-- ====================================================================
-- РАЗДЕЛ 1. РАНЖИРУЮЩИЕ ОКОННЫЕ ФУНКЦИИ (ROW_NUMBER, RANK, DENSE_RANK)
-- Задание 1: Постройте рейтинг товаров по цене внутри каждой категории 
-- с помощью ROW_NUMBER, RANK и DENSE_RANK; поясните, чем различаются 
-- их результаты на строках с равными значениями.
-- Назначение: сравнительный анализ поведения ранжирующих функций при наличии 
-- товаров с одинаковой стоимостью в рамках одной товарной категории.
-- ====================================================================

SELECT 
    c.name                                                 AS category_name,
    p.title                                                AS product_title,
    p.price,
    ROW_NUMBER() OVER (
        PARTITION BY p.category_id 
        ORDER BY p.price DESC
    )                                                      AS row_num,
    RANK() OVER (
        PARTITION BY p.category_id 
        ORDER BY p.price DESC
    )                                                      AS rnk,
    DENSE_RANK() OVER (
        PARTITION BY p.category_id 
        ORDER BY p.price DESC
    )                                                      AS dense_rnk
FROM products AS p
JOIN categories AS c ON c.id = p.category_id
WHERE p.category_id = 4  -- Демонстрация на категории «Смартфоны» с равными ценами
ORDER BY p.price DESC, p.id
LIMIT 10;

-- Также демонстрация с именованным окном WINDOW:
SELECT 
    c.name                                                 AS category_name,
    p.title                                                AS product_title,
    p.price,
    ROW_NUMBER() OVER w                                    AS row_num,
    RANK()       OVER w                                    AS rnk,
    DENSE_RANK() OVER w                                    AS dense_rnk
FROM products AS p
JOIN categories AS c ON c.id = p.category_id
WINDOW w AS (PARTITION BY p.category_id ORDER BY p.price DESC)
ORDER BY c.name, p.price DESC
LIMIT 15;


-- ====================================================================
-- РАЗДЕЛ 2. ТОП-N В ГРУППЕ С ИСПОЛЬЗОВАНИЕМ CTE
-- Задание 2: Для каждой категории выведите три самых дорогих товара 
-- (нумерация в окне и фильтрация через CTE).
-- Назначение: формирование витрины премиальных товаров (топ-3 по цене) 
-- для каждой категории маркетплейса с отсечением остальных позиций через CTE.
-- ====================================================================

WITH ranked_products AS (
    SELECT 
        c.name         AS category_name,
        p.id           AS product_id,
        p.title        AS product_title,
        p.price,
        ROW_NUMBER() OVER (
            PARTITION BY p.category_id 
            ORDER BY p.price DESC, p.id ASC
        ) AS rank_in_category
    FROM products AS p
    JOIN categories AS c ON c.id = p.category_id
    WHERE p.is_active = TRUE
)
SELECT 
    category_name,
    rank_in_category,
    product_title,
    price
FROM ranked_products
WHERE rank_in_category <= 3
ORDER BY category_name, rank_in_category;


-- ====================================================================
-- РАЗДЕЛ 3. НАРАСТАЮЩИЙ ИТОГ ВЫРУЧКИ ПО ДНЯМ (RUNNING TOTAL)
-- Задание 3: Вычислите нарастающий итог выручки по дням оконной 
-- агрегатной функцией.
-- Назначение: финансовый мониторинг динамики накопленной выручки площадки 
-- по дням оформления заказов (исключая отмененные заказы).
-- ====================================================================

SELECT 
    o.created_at::date AS order_date,
    ROUND(SUM(oi.quantity * oi.unit_price), 2) AS day_revenue,
    ROUND(SUM(SUM(oi.quantity * oi.unit_price)) OVER (
        ORDER BY o.created_at::date
        ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
    ), 2) AS running_total_revenue
FROM orders AS o
JOIN order_items AS oi ON oi.order_id = o.id
WHERE o.status != 'cancelled'
GROUP BY o.created_at::date
ORDER BY order_date;


-- ====================================================================
-- РАЗДЕЛ 4. ДОЛЯ ПРОДАВЦА В ВЫРУЧКЕ КАТЕГОРИИ (PARTITION BY)
-- Задание 4: С помощью SUM(...) OVER (PARTITION BY ...) посчитайте 
-- долю выручки каждого продавца в выручке его категории.
-- Назначение: оценка рыночной концентрации и вклада каждого магазина-продавца 
-- в общий товарооборот соответствующей товарной категории (в рублях и в %).
-- ====================================================================

SELECT 
    c.name                                       AS category_name,
    s.store_name                                 AS seller_name,
    ROUND(SUM(oi.quantity * oi.unit_price), 2)   AS seller_category_revenue,
    ROUND(SUM(SUM(oi.quantity * oi.unit_price)) OVER (
        PARTITION BY c.id
    ), 2)                                        AS total_category_revenue,
    ROUND(
        100.0 * SUM(oi.quantity * oi.unit_price) / 
        SUM(SUM(oi.quantity * oi.unit_price)) OVER (PARTITION BY c.id), 
        2
    )                                            AS revenue_share_pct
FROM order_items AS oi
JOIN orders AS o       ON o.id = oi.order_id
JOIN products AS p     ON p.id = oi.product_id
JOIN categories AS c   ON c.id = p.category_id
JOIN sellers AS s      ON s.id = p.seller_id
WHERE o.status != 'cancelled'
GROUP BY c.id, c.name, s.id, s.store_name
ORDER BY c.name, revenue_share_pct DESC;


-- ====================================================================
-- РАЗДЕЛ 5. ФУНКЦИИ СМЕЩЕНИЯ (LAG И LEAD) И ДИНАМИКА ПРИРОСТА
-- Задание 5: Примените LAG и LEAD для сравнения выручки текущего дня 
-- с предыдущим (вычислите прирост).
-- Назначение: анализ ежедневной динамики продаж маркетплейса: сопоставление 
-- с выручкой прошлого (LAG) и будущего (LEAD) дней, расчет абсолютного 
-- и процентного прироста (темпа роста).
-- ====================================================================

WITH daily_revenue AS (
    SELECT 
        o.created_at::date AS order_date,
        ROUND(SUM(oi.quantity * oi.unit_price), 2) AS revenue
    FROM orders AS o
    JOIN order_items AS oi ON oi.order_id = o.id
    WHERE o.status != 'cancelled'
    GROUP BY o.created_at::date
)
SELECT 
    order_date,
    revenue,
    LAG(revenue, 1)  OVER (ORDER BY order_date) AS prev_day_revenue,
    LEAD(revenue, 1) OVER (ORDER BY order_date) AS next_day_revenue,
    ROUND(revenue - LAG(revenue, 1) OVER (ORDER BY order_date), 2) AS abs_growth,
    ROUND(
        100.0 * (revenue - LAG(revenue, 1) OVER (ORDER BY order_date)) / 
        NULLIF(LAG(revenue, 1) OVER (ORDER BY order_date), 0), 
        2
    ) AS rel_growth_pct
FROM daily_revenue
ORDER BY order_date;


-- ====================================================================
-- РАЗДЕЛ 6. СРАВНЕНИЕ ОКОННОЙ ФУНКЦИИ И ОБЫЧНОЙ ГРУППИРОВКИ (GROUP BY)
-- Задание 6: Решите одну из задач двумя способами — оконной функцией 
-- и обычной группировкой — и поясните, почему оконная функция здесь удобнее.
-- Задача: Сопоставление цены каждого отдельного товара со средней ценой 
-- по его категории и вычисление отклонения от среднего показателя.
-- ====================================================================

-- 6.1. Способ 1: Использование оконной функции AVG(...) OVER (PARTITION BY ...)
-- Преимущество: сохранение детальных строк таблицы без сжатия данных, 
-- лаконичный синтаксис, выполнение за один проход без повторных обращений к таблице.
SELECT 
    p.id           AS product_id,
    p.title        AS product_title,
    c.name         AS category_name,
    p.price,
    ROUND(AVG(p.price) OVER (PARTITION BY p.category_id), 2)           AS category_avg_price,
    ROUND(p.price - AVG(p.price) OVER (PARTITION BY p.category_id), 2) AS price_diff_from_avg
FROM products AS p
JOIN categories AS c ON c.id = p.category_id
WHERE p.is_active = TRUE AND c.id = 4
ORDER BY p.price DESC
LIMIT 10;

-- 6.2. Способ 2: Классическая группировка GROUP BY с подзапросом и JOIN
-- Недостаток: GROUP BY схлопывает строки до одной на категорию, поэтому 
-- для возврата детальных данных требуется отдельный подзапрос и дополнительное 
-- соединение (JOIN), что приводит к повторному чтению таблицы products и громоздкому коду.
SELECT 
    p.id           AS product_id,
    p.title        AS product_title,
    c.name         AS category_name,
    p.price,
    cat_avg.category_avg_price,
    ROUND(p.price - cat_avg.category_avg_price, 2) AS price_diff_from_avg
FROM products AS p
JOIN categories AS c ON c.id = p.category_id
JOIN (
    SELECT 
        category_id,
        ROUND(AVG(price), 2) AS category_avg_price
    FROM products
    WHERE is_active = TRUE
    GROUP BY category_id
) AS cat_avg ON cat_avg.category_id = p.category_id
WHERE p.is_active = TRUE AND c.id = 4
ORDER BY p.price DESC
LIMIT 10;
