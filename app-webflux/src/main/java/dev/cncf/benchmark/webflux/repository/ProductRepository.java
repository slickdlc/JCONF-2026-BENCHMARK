package dev.cncf.benchmark.webflux.repository;

import dev.cncf.benchmark.webflux.model.Product;
import org.springframework.data.r2dbc.repository.Query;
import org.springframework.data.repository.reactive.ReactiveCrudRepository;
import reactor.core.publisher.Flux;

/**
 * Reactive R2DBC repository for Product entities.
 */
public interface ProductRepository extends ReactiveCrudRepository<Product, Long> {

    Flux<Product> findByCategory(String category);

    /**
     * Intentionally heavier query for benchmark purposes:
     * selects a random subset of products.
     */
    @Query("SELECT * FROM products ORDER BY RANDOM() LIMIT 10")
    Flux<Product> findRandomProducts();
}
