package dev.cncf.benchmark.mvc.repository;

import dev.cncf.benchmark.mvc.model.Product;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Query;

import java.util.List;

/**
 * JPA repository for Product entities.
 */
public interface ProductRepository extends JpaRepository<Product, Long> {

    List<Product> findByCategory(String category);

    /**
     * Intentionally heavier query for benchmark purposes:
     * selects a random subset of products.
     */
    @Query(value = "SELECT * FROM products ORDER BY RANDOM() LIMIT 10", nativeQuery = true)
    List<Product> findRandomProducts();
}
