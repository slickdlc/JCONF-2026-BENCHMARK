package dev.cncf.benchmark.mvc.repository;

import dev.cncf.benchmark.mvc.model.Product;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;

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

    /**
     * Benchmark query for the DB-pool scenario: cheap indexed PK range scan plus a
     * deterministic server-side wait (pg_sleep). The connection is held for
     * ~latencySeconds while Postgres burns ~0 CPU, so the bottleneck is the
     * connection pool (poolSize / latency), not the database CPU.
     */
    @Query(value = "SELECT p.* FROM products p, pg_sleep(:latencySeconds) "
            + "WHERE p.id BETWEEN :fromId AND :toId ORDER BY p.id", nativeQuery = true)
    List<Product> findProductRangeWithLatency(@Param("fromId") long fromId,
                                              @Param("toId") long toId,
                                              @Param("latencySeconds") double latencySeconds);
}
