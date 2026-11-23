package dev.cncf.benchmark.webflux.repository;

import dev.cncf.benchmark.webflux.model.Product;
import org.springframework.data.r2dbc.repository.Query;
import org.springframework.data.repository.query.Param;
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

    /**
     * Benchmark query for the DB-pool scenario: cheap indexed PK range scan plus a
     * deterministic server-side wait (pg_sleep). The connection is held for
     * ~latencySeconds while Postgres burns ~0 CPU, so the bottleneck is the
     * connection pool (poolSize / latency), not the database CPU.
     * Must be kept identical to the JPA version in the MVC variants.
     */
    @Query("SELECT p.* FROM products p, pg_sleep(:latencySeconds) "
            + "WHERE p.id BETWEEN :fromId AND :toId ORDER BY p.id")
    Flux<Product> findProductRangeWithLatency(@Param("fromId") long fromId,
                                              @Param("toId") long toId,
                                              @Param("latencySeconds") double latencySeconds);
}
