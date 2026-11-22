-- =============================================
-- Seed data for benchmark database
-- Creates products table and inserts 1000 rows
-- =============================================

CREATE TABLE IF NOT EXISTS products (
    id BIGSERIAL PRIMARY KEY,
    name VARCHAR(255) NOT NULL,
    description TEXT,
    price DOUBLE PRECISION,
    category VARCHAR(100)
);

-- Insert 1000 products for realistic DB benchmark
INSERT INTO products (name, description, price, category)
SELECT
    'Product-' || i,
    'Description for product ' || i || '. This is a benchmark test product with enough text to simulate real-world payload sizes.',
    ROUND((RANDOM() * 1000)::numeric, 2),
    CASE (i % 5)
        WHEN 0 THEN 'electronics'
        WHEN 1 THEN 'clothing'
        WHEN 2 THEN 'books'
        WHEN 3 THEN 'food'
        WHEN 4 THEN 'sports'
    END
FROM generate_series(1, 1000) AS i
ON CONFLICT DO NOTHING;

-- Create index for category queries
CREATE INDEX IF NOT EXISTS idx_products_category ON products(category);
